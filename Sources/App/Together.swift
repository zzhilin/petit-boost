import AppKit
import notify

/// Petit Mac and the game with one icon in the Dock. While Petit Mac is open, the game has none of its own
/// (Sources/GameLibrary/dock.h), so Petit Mac's icon has to do for both: quitting Petit Mac quits the game, and coming
/// to Petit Mac from another app leads back to the game. Nothing of this happens when the game is on its own: with the
/// switch off, with an older library in the game, or after Petit Mac crashed. Then the game has its own icon.
final class Together: NSObject {
    /// How Petit Mac ended.
    enum End: Equatable {
        case quit  // by its own Quit
        case forced  // Force Quit, or macOS logs you out
        case failed(String)  // nobody asked for it

        /// `status` is written as for `waitpid`. `fault`: macOS ended it, because memory ran out or its files were
        /// damaged.
        init(status: Int32, fault: Bool) {
            let signal = status & 0x7F
            let code = status >> 8 & 0xFF
            switch signal {
            case 0: self = code == 0 ? .quit : .failed("status \(code)")
            case SIGKILL where fault: self = .failed("closed by macOS")
            case SIGKILL, SIGTERM: self = .forced
            default: self = .failed("signal \(signal)")
            }
        }
    }

    /// Who is in front. The lock screen, questions from macOS and our own panel come and go by themselves, so they
    /// don't count.
    enum Front { case petitMac, game, other }

    private let places: Places
    private var ends: [pid_t: Watch] = [:]  // of Petit Mac
    private var before: Front?  // who was in front the last time that somebody was
    private var wanted = Date.distantPast  // when you asked our panel for Petit Mac
    private var led = (at: Date.distantPast, times: 0)  // when a click on Petit Mac's icon led back to the game
    private var touched = Date.distantPast  // when you clicked Petit Mac itself, if that was your last click
    private var spared = Date.distantPast  // until then an end of Petit Mac is not meant for the game
    private var isLocked = false  // the lock screen came while you played, and nobody else since
    private var isEnding = false, lines = 0
    var isBusy: () -> Bool = { false }  // our panel ends the game itself

    // The tests put their own things here.
    var bring: (pid_t) -> Void = Together.bring
    var petitMac: () -> Set<pid_t>
    var look: () -> Windows = { Windows.now() }
    // the displays without the Dock and the menu bar
    var free: () -> [NSRect] = { NSScreen.screens.map(\.visibleFrame) }
    lazy var clickedPetitMac: () -> Bool = { [weak self] in self?.lastClickWasOnPetitMac() ?? false }

    init(_ places: Places) {
        self.places = places
        petitMac = { PetitMac.programs(places) }
    }

    func start() {
        follow()
        guard !places.practice else { return }  // what really happens on this Mac doesn't count for a stand-in home
        before = NSWorkspace.shared.frontmostApplication.flatMap(who)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(activated), name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    func stop() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        ends = [:]
    }

    /// The running game, if Petit Mac's icon stands for it. The library notes when that begins and when it is over.
    static func game(_ places: Places) -> pid_t? {
        guard let game = Playing(places).game, Report.logged(places, since: Playing.started(game)) == true else {
            return nil
        }
        let log = Report.log(places)
        guard let yes = log.range(of: "\ndock: Petit Mac's icon stands for both", options: .backwards) else {
            return nil
        }
        return log.range(of: "\ndock: the game is on its own", range: yes.upperBound..<log.endIndex) == nil ? game : nil
    }

    /// The game is only just starting, and the library in it has not looked for Petit Mac yet. Without Petit Mac it
    /// would come up on its own.
    static func isStarting(_ places: Places) -> Bool {
        guard let game = Playing(places).game, let start = Playing.started(game), abs(start.timeIntervalSinceNow) < 60,
            Layer(places).state() == .boosted
        else { return false }
        guard let isActive = Report.logged(places, since: start) else { return true }  // it is not even loaded
        let log = Report.log(places)
        let last = log.range(of: "\ndock: ", options: .backwards)
        // A game that draws without a word about the Dock has its own icon: the switch was off when it was started.
        return isActive && (last.map { log[$0.upperBound...].hasPrefix("ready") } ?? !log.contains("\nthe first image"))
    }

    private func note(_ text: String) {
        if lines < 100 {
            lines += 1
            Log.note(text)
        }
    }

    // MARK: quitting

    /// Looks for Petit Macs that were opened in the meantime.
    func follow() {
        for pid in PetitMac.programs(places) where ends[pid] == nil {
            ends[pid] = Watch(pid) { [weak self] in self?.ended(pid, $0) }
        }
    }

    private func ended(_ pid: pid_t, _ how: End) {
        ends[pid] = nil
        // a second copy of it can still be open
        guard ends.isEmpty, !isEnding, !isBusy(), Together.game(places) != nil || Together.isStarting(places) else {
            return
        }
        if case .failed(let why) = how {
            note("Petit Mac did not end the usual way (\(why)); the game goes on")
            return
        }
        guard spared < Date() else {
            note("Petit Mac ended because its window was closed or its icon dragged away; the game goes on")
            return
        }
        guard places.isOn(.dock) else {
            note("Petit Mac was quit; the game goes on, because the switch was turned off")
            return
        }
        isEnding = true
        note(
            how == .quit
                ? "Petit Mac was quit, so the game quits too"
                : "Petit Mac was closed by force, so the game is closed too")
        DispatchQueue.global(qos: .userInitiated).async { [places] in
            // Force Quit is also the way out when the game hangs, so that one waits less for an answer.
            let result = Result { try PetitMac.stopGame(places, patience: how == .quit ? 12 : 4) }
            DispatchQueue.main.async { [self] in
                isEnding = false
                if case .failure(let error) = result { note("\(error)") }
            }
        }
    }

    /// Tells how a program ends. Normally macOS tells that only the program that started it.
    final class Watch {
        private let source: DispatchSourceRead

        init?(_ pid: pid_t, ended: @escaping (End) -> Void) {
            let queue = kqueue()
            guard queue >= 0 else { return nil }
            // NOTE_EXIT_DETAIL and what it can say, see sys/event.h
            let detail: UInt32 = 0x0200_0000
            let faults = 0x0007_0000
            var ask = kevent(
                ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
                fflags: UInt32(NOTE_EXIT) | UInt32(NOTE_EXITSTATUS) | detail, data: 0, udata: nil)
            // it has ended already
            guard kevent(queue, &ask, 1, nil, 0, nil) == 0 else {
                close(queue)
                return nil
            }
            source = DispatchSource.makeReadSource(fileDescriptor: queue, queue: .main)
            source.setEventHandler {
                var answer = kevent()
                var soon = timespec()
                guard kevent(queue, nil, 0, &answer, 1, &soon) == 1 else { return }
                ended(End(status: Int32(answer.data & 0xFFFF), fault: answer.data & faults != 0))
            }
            source.setCancelHandler { close(queue) }
            source.resume()
        }

        deinit { source.cancel() }
    }

    // MARK: the way back to the game

    @objc private func activated(_ n: Notification) {
        guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        if let now = who(app) {
            came(now)
            return
        }
        // Somebody without an icon lies over the game: the lock screen, a question from macOS, another app's menu. When
        // they go, macOS brings the next app that has an icon, so never the game. Petit Mac then means the game, as
        // after any other app. After the lock screen nobody chose the one that comes.
        guard before == .game else { return }
        before = .other
        isLocked = app.bundleIdentifier == "com.apple.loginwindow"
        // The Force Quit window and the question before a restart belong to that program too. After those you choose
        // yourself who comes.
        if isLocked {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                if self?.screenIsLocked() == false { self?.isLocked = false }
            }
        }
    }

    var screenIsLocked: () -> Bool = {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    private func who(_ app: NSRunningApplication) -> Front? {
        if app.bundleIdentifier == Known.petitMacID { return .petitMac }
        if isGame(app.executableURL?.path) { return .game }
        return app.activationPolicy == .regular ? .other : nil
    }

    private func isGame(_ path: String?) -> Bool {
        path?.hasPrefix((realPath(places.runtime) ?? places.runtime) + "/") == true
    }

    /// Somebody else is in front now.
    func came(_ now: Front) {
        // A click on its icon also makes Petit Mac activate itself, which can come a moment after the game is there.
        // Then it is still the same click.
        let same = before == .game && abs(led.at.timeIntervalSinceNow) < 1 && led.times < 4
        let last = same ? .other : before
        let unlocked = isLocked && now != .game
        before = now
        isLocked = false
        guard
            unlocked
                || now == .petitMac
                    && Together.leadsBack(
                        from: last, wanted: abs(wanted.timeIntervalSinceNow) < 5, clicked: clickedPetitMac()),
            let game = Together.game(places), !Together.hasIcon(game)
        else { return }
        led = same ? (led.at, led.times + 1) : (Date(), 1)
        note(
            unlocked
                ? "The lock screen is gone: back to the game"
                : same
                    ? "Petit Mac came to the front once more: back to the game"
                    : "From another app to Petit Mac: on to the game")
        bring(game)
    }

    /// Petit Mac has come to the front. Is it the game you want? The Dock and Command-Tab show only one icon for both.
    /// - From the game: no, you want Petit Mac.
    /// - From another app: yes, unless you clicked a window of Petit Mac or asked our panel for it.
    static func leadsBack(from last: Front?, wanted: Bool, clicked: Bool) -> Bool {
        last == .other && !wanted && !clicked
    }

    /// You asked our panel for Petit Mac itself.
    func wantsPetitMac() { wanted = Date() }

    /// The button in our panel.
    func back() { if let game = Playing(places).game { bring(game) } }

    private static func hasIcon(_ game: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: game)?.activationPolicy == .regular
    }

    /// The game has a window, and another app is in front.
    static func isBehind(_ game: pid_t) -> Bool {
        // without a window it is not an app yet
        guard let app = NSRunningApplication(processIdentifier: game), app.activationPolicy != .prohibited else {
            return false
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier != game
    }

    /// macOS lets a program without an icon, as we are one, bring another program to the front. If it doesn't, our
    /// library in the game tries it from there, and gives the game its icon back when that fails, too.
    static func bring(_ game: pid_t) {
        func front() -> pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        let old = front()
        NSRunningApplication(processIdentifier: game)?.activate(options: [])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard front() == old, old != game else { return }  // it is there, or you have gone on to something else
            Log.note("macOS did not bring the game to the front, so the game is asked itself")
            notify_post("com.user.petitboost.come.\(game)")
        }
    }

    // MARK: clicks

    /// You clicked somewhere in another app, maybe with the Command key held down. The menu bar listens for that while
    /// Petit Mac is open.
    func clicked(at p: NSPoint, command: Bool = false) {
        let now = look().all.filter { $0.alpha > 0 && $0.has(p) }
        touched = .distantPast
        spared = .distantPast
        // While you play, the game covers the menu bar and Petit Mac's window and gets the click. With Command, too:
        // that is its Alt key.
        guard !now.contains(where: { $0.layer > Windows.icons && isGame(Playing.path($0.owner)) }) else { return }
        if isPetitMac(p, now) { touched = Date() }
        // Two ways to end Petit Mac that are not meant for the game. Dragging an icon out of the menu bar with Command
        // ends its app. And without that icon Petit Mac ends together with its window, whose red button is in the upper
        // left corner.
        let red =
            Together.window(now).map {
                petitMac().contains($0.owner) && p.x - $0.frame.minX < 40 && $0.frame.maxY - p.y < 40
            } == true
        spared =
            command && now.contains { Together.bar.contains($0.layer) } ? Date() + 30 : red ? Date() + 3 : .distantPast
    }

    /// The last click, less than a second ago, went to Petit Mac itself and not to its icon in the Dock.
    private func lastClickWasOnPetitMac() -> Bool {
        if abs(touched.timeIntervalSinceNow) < 1 { return true }
        // macOS told of Petit Mac faster than of the click. macOS 27 tells the time of a click up to half a second
        // late, but at once that the button is down.
        guard !places.practice,
            NSEvent.pressedMouseButtons & 1 != 0
                || CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown) < 1
        else { return false }
        let p = NSEvent.mouseLocation
        return isPetitMac(p, look().all.filter { $0.alpha > 0 && $0.has(p) })
    }

    /// Does a click here mean Petit Mac itself? Yes on its window, on its own menu, on the menu of its icon in the Dock
    /// (that one lists the window), and in the menu bar, where its other icon is. `here`: what lies at this place, from
    /// front to back.
    private func isPetitMac(_ p: NSPoint, _ here: [Windows.One]) -> Bool {
        let menus = petitMac().union(here.filter { $0.layer == Together.dock }.map(\.owner))
        if here.contains(where: {
            Together.bar.contains($0.layer) || $0.layer > Windows.icons && menus.contains($0.owner)
        }) {
            return true
        }
        guard let one = Together.window(here), petitMac().contains(one.owner) else { return false }
        // the Dock covers the whole display, so only the place tells whether it was meant
        return free().contains { NSMouseInRect(p, $0, false) }
    }

    private static let dock = Int(CGWindowLevelForKey(.dockWindow)),
        bar = [Int(CGWindowLevelForKey(.mainMenuWindow)), Windows.icons]
    /// The normal window that is in front here.
    private static func window(_ here: [Windows.One]) -> Windows.One? { here.first { $0.layer < dock } }
}
