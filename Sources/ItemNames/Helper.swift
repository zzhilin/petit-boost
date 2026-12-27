import AppKit

/// The program that shows the item names (PetitBoost --names). The background part starts it with the game, see
/// NamesKeeper. It works from outside: it looks at the game's window, the way a program for screen sharing does
/// (Sight.swift), recognises the items in the lists and writes their names over the game. It only looks: nothing is
/// played or pressed, and nothing of it is inside the game. While the game is not in front it only checks that it still
/// answers, and it ends with the game, with the background part or with the switch.
final class NamesHelper: NSObject, NSApplicationDelegate {
    private let places: Places
    private let unseen: Double?  // for tests: nothing can be seen, and the program tells about it after so many seconds
    private var game: pid_t = 0, lock: Int32 = -1, watches: [DispatchSourceProtocol] = []
    private var catalogue: Catalogue!, reader: NamesReader!
    private var language = Language.chinese
    private let feed = Feed()
    // nil in a stand-in home: a test must not make macOS ask anything
    private var sight: Sight?
    // nil in a stand-in home, unless a test wants them. The keys only for real
    private var overlay: NameOverlay?, field: SearchField?, keys: Keys?
    private var state = NamesState()
    // looked up again now and then, but only while the window is looked at
    private var place: PicturePlace?, clock: Timer?
    private var free = FreePointer(), pointerClock: Timer?
    private var startClock: Timer?, still = 0, before = NSRect.zero  // until macOS' chooser has opened by itself
    private var chooserClock: Timer?  // while it is open
    // with the permission: how often the window was lost or not found since the last picture; you know that it works
    private var misses = 0, isGreeted = false
    // what to say when the game is in front again, and the display neither asleep nor locked
    private var hint: String?, isAway = false, asks = 0
    private var searchEnds: DispatchWorkItem?  // the building list is gone
    private var activity: NSObjectProtocol?

    init(_ places: Places, unseen: Double? = nil) {
        self.places = places
        self.unseen = unseen
    }

    /// Ends the helper from outside, whoever has started it. Afterwards it writes nothing into our folder any more.
    static func end(_ places: Places) {
        for _ in 0..<100 {
            guard let running = Background.holder(of: places.namesLock), running.pid > 1 else { break }
            kill(running.pid, SIGTERM)
            usleep(20_000)
        }
    }

    /// Runs until the program is stopped.
    func run() -> Never {
        let parent = getppid()
        // nothing to do, or another one is running
        guard parent > 1, places.isOn(.names), let game = Playing(places).itself,
            let lock = Background.claim(places.namesLock)
        else { exit(0) }
        self.game = game
        self.lock = lock
        Log.file = places.log
        guard let package = Package.current,
            let catalogue = Catalogue(file: places.newNames) ?? Catalogue(file: package.names)
        else {
            Log.note("item names: the pictures of the items are missing")
            exit(1)
        }
        self.catalogue = catalogue
        let wanted = places.namesLanguage ?? Language.game(places) ?? .mac
        language = catalogue.languages.contains(wanted) ? wanted : .chinese
        catalogue.speak(language)
        Log.note("item names: in \(language.rawValue)\(places.namesLanguage == nil ? ", as the game" : "")")
        Background.announce(lock, build: package.build)
        for pid in [game, parent] {  // the background part can also crash, and then nobody else would end us
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            source.setEventHandler { [unowned self] in end() }
            source.resume()
            watches.append(source)
        }
        if places.practice && unseen == nil {
            begin()
            RunLoop.main.run()
        } else {
            let app = NSApplication.shared
            app.setActivationPolicy(unseen == nil ? .accessory : .prohibited)  // no icon in the Dock
            app.delegate = self
            app.run()
        }
        exit(0)
    }

    func applicationDidFinishLaunching(_ n: Notification) { begin() }

    /// When you log out or quit us, macOS asks us instead of sending a signal.
    func applicationWillTerminate(_ n: Notification) { end() }

    /// macOS can take us for the background part, because both are the same app.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        Summons.send(places)
        return false
    }

    private func begin() {
        reader = NamesReader(catalogue, feed, amounts: places.amounts, unnamed: places.unnamed) { [unowned self] in
            found($0)
        }
        signal(SIGTERM, SIG_IGN)  // from now on there may be amounts to save
        // it works even if the main thread hangs
        let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global(qos: .userInitiated))
        stop.setEventHandler { [unowned self] in end() }
        stop.resume()
        watches.append(stop)
        watchMainThread()
        if !places.practice || unseen != nil { addDisplay() }
        if let f = openFile(places.support, O_EVTONLY | O_CLOEXEC) {  // the switches in the panel are files in there
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: f, eventMask: [.write, .rename, .delete], queue: .main)
            source.setEventHandler { [unowned self] in lookAround() }
            source.resume()
            watches.append(source)
        }
        try? places.set(namesWait: !Permission.isGiven(places))
        lookAround()
        if let unseen {
            DispatchQueue.main.asyncAfter(deadline: .now() + unseen) { [self] in
                print(words)
                end()
            }
        }
    }

    private func addDisplay() {
        let overlay = NameOverlay(catalogue, unseen: unseen != nil)
        let field = SearchField(language, unseen: unseen != nil)
        self.overlay = overlay
        self.field = field
        field.changed = { [unowned self] in
            overlay.search = $0
            update()
        }
        field.ended = { [unowned self] keep in
            if !keep { overlay.search = "" }
            update()
        }
        // what really happens on this Mac doesn't count for a test
        guard !places.practice, unseen == nil else {
            practise()
            return
        }
        keys = Keys()
        keys?.pressed = { [unowned self] in pressed($0) }
        let isAllowed = Permission.isGiven(places)
        let sight = Sight(game, feed, isAllowed: isAllowed)
        self.sight = sight
        try? places.set(maySee: isAllowed)  // the panel shows it
        sight.answered = { [unowned self] in answered($0) }
        sight.lost = { [unowned self] why, how in
            Log.note(
                "item names: \(isAllowed ? "the game's window is not seen any more" : "your choice of the window does not count any more"): \(why)"
            )
            isAway = how == .away
            if !isAllowed { say(later: language.say(.again)) } else { findAgain(how) }
            update()
        }
        sight.waits = { [unowned self] in
            Log.note("item names: macOS does not answer, so it may be asking you")
            say(later: language.say(.asking))
        }
        // Not when the game has been running for a while: then the background part was replaced, or we crashed, and
        // nobody expects a question.
        if isAllowed {
            startClock = tick(1) { [unowned self] in waitForGame() }
        } else if let start = Playing.started(game), Date().timeIntervalSince(start) < 120 {
            startClock = tick(1) { [unowned self] in waitForGame() }
        } else {
            say(later: language.say(.choose))
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(
            self, selector: #selector(activated), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        workspace.addObserver(
            self, selector: #selector(displaysChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(cameBack), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(displaysChanged), name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
    }

    /// From any thread. The reader saves the last amounts, there is nothing else to put away.
    private func end() -> Never {
        reader?.stop()
        try? places.set(namesWait: false)
        if free.signs.looks > 0 {
            Log.note(
                "item names: asked for the window \(asks) times; of \(free.signs.looks) looks at the pointer it was visible in \(free.signs.visible) and moved in \(free.signs.moved)"
            )
        }
        _exit(0)
    }

    /// Should the main thread ever hang, nobody here would notice that you go on to another app: macOS would go on
    /// giving our keys to us there, too, and the names would stay on the display. So it is asked every five seconds,
    /// and after four questions without an answer this program ends. The background part starts a new one.
    private func watchMainThread() {
        let queue = DispatchQueue(label: "item names: still there", qos: .utility)
        let clock = DispatchSource.makeTimerSource(queue: queue)
        var open = 0
        // the time in which the Mac sleeps doesn't count
        clock.schedule(deadline: .now() + 5, repeating: 5, leeway: .seconds(1))
        clock.setEventHandler { [unowned self] in
            if open == 4 {
                Log.note("item names: this program has not answered for twenty seconds, so it ends")
                end()
            }
            open += 1
            DispatchQueue.main.async { queue.async { open = 0 } }
        }
        clock.resume()
        watches.append(clock)
    }

    // MARK: what happens around us

    /// The game has no icon in the Dock while Petit Mac's stands for both. macOS tells of it all the same when it comes
    /// to the front.
    @objc private func activated(_ n: Notification) {
        state.isInFront =
            (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier == game
        update()
        cameBack()  // the lock screen counts as another app
    }

    @objc private func cameBack() {
        isAway = false
        sayHint()
    }

    @objc private func displaysChanged() {
        if clock != nil { findPlace() }
        update()
    }

    /// Something in our folder has changed, maybe a switch.
    private func lookAround() {
        guard places.isOn(.names) else { end() }
        if places.takesChoice() { ask() }
        overlay?.onlyPointed = places.onlyPointed
        state.isInFront =
            places.practice
            ? FileManager.default.fileExists(atPath: places.home + "/game-is-in-front")
            : NSWorkspace.shared.frontmostApplication?.processIdentifier == game
        update()
        sayHint()
    }

    /// The reader has something new.
    private func found(_ new: NamesReader.Found) {
        guard state.isReading else { return }  // it was still on its way when you left the game
        misses = 0
        state.found = new
        update()
    }

    // MARK: choosing the game's window

    /// At the start of a game macOS' chooser opens by itself, once: when the game's window has not changed for some
    /// seconds. Until then the game only loads. With the permission nothing opens, and it is done again after each
    /// break.
    private func waitForGame() {
        let window = state.isInFront && !isAway ? PicturePlace.window(of: game, in: .now()) : nil
        let now = window?.frame ?? .zero
        still = now == before && now.width >= 640 ? still + 1 : 0
        before = now
        if still >= (sight?.isAllowed == true ? 2 : 5) { ask(byItself: true) }
    }

    /// Only with the permission. Not when you have ended it yourself, and not for ever.
    private func findAgain(_ how: Sight.Loss) {
        if how == .other { misses += 1 }
        guard NamesHelper.goesOn(how, misses: misses) else {
            say(later: language.say(.stopped))
            return
        }
        startClock?.invalidate()
        still = 0
        before = .zero
        startClock = tick(1) { [unowned self] in waitForGame() }
    }
    static func goesOn(_ how: Sight.Loss, misses: Int) -> Bool { how != .stopped && misses < 3 }

    /// Opens macOS' chooser. It can't get past a window that lies above all others, as the game's does while the game
    /// is in front. When another program is in front, Wine puts it back among the others. So we come to the front
    /// first, and nothing of ours is on the display meanwhile.
    private func ask(byItself: Bool = false) {
        startClock?.invalidate()
        startClock = nil
        hint = nil
        asks += 1
        guard let sight, !(byItself && sight.isAsking) else { return }
        if !byItself { misses = 0 }
        guard !sight.isAllowed else {
            sight.find()
            return
        }
        sight.look(false)
        overlay?.clear()
        field?.close()
        raise(until: Date() + 1) { [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            self?.makeRoom(until: Date() + 2, byItself)
        }
    }

    /// In the chooser you point at what lies on top, and that can be another window, for example Petit Mac's when you
    /// come from the panel. So the game comes to the front first.
    private func raise(until end: Date, _ next: @escaping () -> Void) {
        guard let app = NSRunningApplication(processIdentifier: game), !app.isActive, Date() < end else {
            return next()
        }
        app.activate(options: [])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.raise(until: end, next) }
    }

    private func makeRoom(until end: Date, _ byItself: Bool) {
        let level = PicturePlace.window(of: game, in: .now())?.layer ?? 0
        if NSApp.isActive && level == 0 || !byItself && Date() > end {
            Log.note(
                "item names: macOS' chooser opens\(byItself ? " by itself" : ""); we are \(NSApp.isActive ? "" : "not ")in front, the game's window is in layer \(level)"
            )
            sight?.ask()
            keepBack()
        } else if Date() < end {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.makeRoom(until: end, byItself)
            }
        } else {
            let isActive = NSApp.isActive  // the game was in front before, so it gets that back
            // when you press it, macOS knows that you want us
            Log.note(
                "item names: \(isActive ? "the game's window stays in layer \(level)" : "macOS did not let us come to the front"), so the chooser waits for the key"
            )
            if isActive { Together.bring(game) }
            say(later: language.say(.choose))
        }
    }

    /// As soon as its chooser is open, macOS brings the window that was in front back to the front: the game's. Then
    /// Wine lifts that above all others again, and there the chooser can't offer it. So whenever the game comes to the
    /// front while you choose, we go in front of it.
    private func keepBack() {
        chooserClock?.invalidate()
        var times = 0
        chooserClock = tick(0.15) { [unowned self] in
            switch NamesHelper.keep(
                asking: sight?.isAsking == true, front: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                game: game, times: times)
            {
            case .end: stopKeepingBack(times)
            case .wait: break
            case .goInFront:
                times += 1
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
    /// Not for ever: should macOS not tell that its chooser has closed, you must be able to play.
    enum Keep { case end, wait, goInFront }
    static func keep(asking: Bool, front: pid_t?, game: pid_t, times: Int) -> Keep {
        !asking || times >= 20 ? .end : front == game ? .goInFront : .wait
    }
    private func stopKeepingBack(_ times: Int) {
        chooserClock?.invalidate()
        chooserClock = nil
        Log.note("item names: while the chooser was open the game came to the front \(times) times")
    }

    private func answered(_ answer: Sight.Answer) {
        if sight?.isAllowed == true {
            switch answer {
            case .chosen:
                Log.note("item names: found the game's window, as you have allowed")
                if !isGreeted {
                    isGreeted = true
                    say(later: language.say(.isOn))
                }
            case .failed(let why):
                Log.note("item names: the game's window was not found, \(why)")
                findAgain(.other)
            case .other, .nothing: break  // only the chooser has these answers
            }
            update()
            return  // nothing has opened, so the game is still in front
        }
        switch answer {
        case .chosen:
            Log.note("item names: you have chosen the game's window")
            say(later: language.say(.isOn))
        case .other(let name):
            Log.note("item names: something else than the game's window was chosen, one of \(name)")
            say(later: language.say(.other, name))
        case .nothing:
            Log.note("item names: nothing was chosen")
            say(later: language.say(.nothing))
        case .failed(let why):
            Log.note("item names: macOS could not open its chooser, \(why)")
            say(later: language.say(.failed))
        }
        update()
        let front = NSWorkspace.shared.frontmostApplication
        // unless you have gone on to another app
        if front == nil || front?.processIdentifier == getpid() || front?.activationPolicy != .regular {
            Together.bring(game)
        }
    }

    // MARK: the display

    /// Brings everything in line with what we know now.
    private func update() {
        // the panel shows it
        if let sight, sight.isChosen != state.isChosen {
            state.isChosen = sight.isChosen
            try? places.set(namesWait: !state.isChosen && !sight.isAllowed)
        }
        state.isSearching = field?.isOpen ?? false
        watchPointer(state.isAwake)
        if !state.isReading {
            state.found = nil
            endSearch()
        }
        stayAwake(state.isAwake)
        reader.want(state.isReading)
        keys?.take(state.keys)
        if !state.isReading {
            clock?.invalidate()
            clock = nil
            place = nil
        } else if clock == nil {
            findPlace()
            // a window can be moved
            clock = tick(1) { [unowned self] in
                let old = place
                findPlace()
                if place != old { update() }
            }
        }
        sight?.look(place != nil, below: place?.title ?? 0)
        if !state.isInFront { overlay?.clear() }  // also a word that is still there: it would lie over the other app
        let shown = state.shown
        endSearch(ifWithout: shown)
        guard let shown, let place else {
            overlay?.hide()
            return
        }
        overlay?.show(shown, over: place.frame, above: place.level)
        if state.isSearching, let overlay { field?.found(overlay.hits) }
    }

    private func findPlace() {
        place =
            places.practice
            ? practicePlace : PicturePlace(of: game, in: .now(), displays: NSScreen.screens.map(\.frame))
    }

    /// For the tests: a file takes the place of the game's window, 1280 x 720 pixels as Picture has them. Each one is
    /// laid out four times as wide and as high.
    private var practicePlace: PicturePlace? {
        state.isChosen
            ? PicturePlace(
                of: 1,
                in: Windows([
                    .init(number: 1, owner: 1, layer: 26, frame: NSRect(x: 0, y: 0, width: 2560, height: 1440))
                ]), displays: []) : nil
    }
    private func practise() {
        guard let small = FileManager.default.contents(atPath: places.home + "/game-window"),
            small.count == 1280 * 720 * 4, let shot = Feed.Shot(small, width: 1280, height: 720, times: 4)
        else { return }
        state.isChosen = true
        state.isFree = true
        // in place of the clock that asks macOS for the pointer
        pointerClock = tick(1 / 60) { [feed] in
            var new = shot
            new.taken = Feed.now
            feed.put(new)
        }
    }

    /// The lists are open only while the pointer is free, so the window is looked at only then.
    private func watchPointer(_ on: Bool) {
        guard on != (pointerClock != nil) else { return }
        pointerClock?.invalidate()
        pointerClock = nil
        state.isFree = false
        guard on else { return }
        func look() {
            state.isFree = free.look(
                visible: FreePointer.isVisible(), at: NSEvent.mouseLocation, now: ProcessInfo.processInfo.systemUptime)
        }
        look()
        pointerClock = tick(0.2) { [unowned self] in
            let old = state.isReading
            look()
            if state.isReading != old { update() }
        }
    }

    private func tick(_ seconds: Double, _ work: @escaping () -> Void) -> Timer {
        let t = Timer(timeInterval: seconds, repeats: true) { _ in work() }
        t.tolerance = seconds / 5
        RunLoop.main.add(t, forMode: .common)
        return t
    }

    /// Without this macOS slows down a program that has no window open, and the names would come late. It doesn't keep
    /// the Mac awake.
    private func stayAwake(_ on: Bool) {
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "item names")
        } else if !on, let old = activity {
            ProcessInfo.processInfo.endActivity(old)
            activity = nil
        }
    }

    // MARK: the keys

    private func pressed(_ key: Keys.Key) {
        switch key {
        case .pause where !state.isChosen: ask()
        case .pause:
            state.isPaused.toggle()
            update()
            say(language.say(state.isPaused ? .paused : .resumed))
        case .only:
            let on = !places.onlyPointed
            do { try places.set(onlyPointed: on) } catch { Log.note("item names: \(error)") }
            overlay?.onlyPointed = on
            say(language.say(on ? .onlyPointed : .all))
        case .search:
            guard let field, let place else { return }
            field.open(overlay?.search ?? "", over: place.frame, above: place.level)
            update()
        }
    }

    private func say(_ text: String, for seconds: Double = 1.5) {
        guard let window = PicturePlace.window(of: game, in: .now()) else { return }
        overlay?.say(text, for: seconds, over: window.frame, above: window.layer)
    }

    /// For what you have to know even when another app is in front now.
    private func say(later text: String) {
        hint = text
        sayHint()
    }
    private func sayHint() {
        if state.isInFront, !isAway, let text = hint {
            hint = nil
            say(text, for: 4)
        }
    }

    private func endSearch() {
        if field?.isOpen == true {
            field?.close()
            state.isSearching = false
        }
        if overlay?.search.isEmpty == false { overlay?.search = "" }
    }

    /// A search belongs to the building list and ends with it. Not at once, because the list can't be read for a moment
    /// while it changes its form.
    private func endSearch(ifWithout shown: Reading?) {
        guard shown?.screen.isBuilding != true, state.isSearching || overlay?.search.isEmpty == false else {
            searchEnds?.cancel()
            searchEnds = nil
            return
        }
        guard searchEnds == nil else { return }
        let work = DispatchWorkItem { [unowned self] in
            searchEnds = nil
            endSearch()
            update()
        }
        searchEnds = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// How things are, for the tests.
    private var words: String {
        let shown = state.shown
        let size = state.found?.size ?? .zero
        return """
            in front \(state.isInFront), chosen \(state.isChosen), asked \(asks), reads \(state.isReading), only pointed \(places.onlyPointed), keys \(state.keys.count)
            picture \(Int(size.width)) x \(Int(size.height)), list \(shown.map { String($0.screen.rawValue) } ?? "-") with \(shown?.tags.count ?? 0) names, place \(place.map { "\($0.frame) above \($0.level)" } ?? "unknown")
            """
    }
}

/// What we know at the moment, and what follows from it. Without any window, so that the tests can go through it.
struct NamesState {
    var isInFront = false, isPaused = false, isSearching = false
    // you have chosen the game's window in macOS' chooser. Then you want the names, even if they were paused
    var isChosen = false { didSet { if isChosen { isPaused = false } } }
    var isFree = false  // the pointer
    var found: NamesReader.Found?

    /// A list can be opened any moment.
    var isAwake: Bool { isInFront && isChosen && !isPaused }
    /// The game's window is looked at. A list that is open is read on, even while the pointer rests.
    var isReading: Bool {
        isAwake && (isFree || isSearching || found.map { $0.reading.screen != .none && !$0.isOld } == true)
    }
    /// What belongs on the display. Nothing when no pictures come any more, but while you type what you look for, the
    /// list stays.
    var shown: Reading? {
        guard isReading, let found, found.reading.screen != .none, !found.isOld || isSearching else { return nil }
        return found.reading
    }
    /// The keys that are ours now. In every other app they do what they always did. The first one also opens the
    /// chooser.
    var keys: Set<Keys.Key> {
        !isInFront
            ? []
            : isPaused || !isChosen
                ? [.pause] : shown?.screen.isBuilding == true ? [.pause, .only, .search] : [.pause, .only]
    }
}

/// Where the game's picture is on the displays, and in which layer. Every program may ask macOS for the places of all
/// windows.
struct PicturePlace: Equatable {
    let frame: NSRect, level: Int
    let title: Double  // how high the title bar above it is, in points. Without one the picture fills the window

    /// Nil when the game has no window on a display, or one with a title bar and a shape that the game has no pictures
    /// for: then nobody knows where the picture begins.
    init?(of game: pid_t, in windows: Windows, displays: [NSRect]) {
        guard let window = PicturePlace.window(of: game, in: windows) else { return nil }
        let all = window.frame
        // A window above the menu bar has no title bar, and neither has one that fills a display.
        let isBare =
            window.layer > 0
            || displays.contains {
                abs($0.minX - all.minX) < 1.5 && abs($0.minY - all.minY) < 1.5 && abs($0.width - all.width) < 1.5
                    && abs($0.height - all.height) < 1.5
            }
        guard
            let title = isBare
                ? 0
                : [28.0, 32].first(where: { title in
                    PicturePlace.shapes.contains { abs(all.width / $0 - (all.height - title)) < 1 }
                })
        else { return nil }
        self.title = title
        level = window.layer
        frame = NSRect(x: all.minX, y: all.minY, width: all.width, height: all.height - title)
    }
    private static let shapes = [16.0 / 9, 16.0 / 10, 64.0 / 27, 43.0 / 18, 32.0 / 9]

    /// The game's largest window that can be seen.
    static func window(of game: pid_t, in windows: Windows) -> Windows.One? {
        func area(_ w: Windows.One) -> Double { w.frame.width * w.frame.height }
        return windows.all.filter { $0.owner == game && $0.alpha > 0 && area($0) > 0 }.max { area($0) < area($1) }
    }
}

/// Reads the game's picture on a thread of its own, the only one that uses the feed, the recogniser, the shop and the
/// amounts. What it finds waits for the main thread in one place, where something newer replaces it. So nothing is ever
/// shown late.
final class NamesReader {
    /// What the newest picture showed, and its size in pixels. `isOld`: the game has not drawn anything since.
    struct Found: Equatable { var reading = Reading(), size = CGSize.zero, isOld = false }

    private let catalogue: Catalogue, feed: Feed, file: String?, blanks: String?, tell: (Found) -> Void
    private let gate = NSCondition(), done = DispatchSemaphore(value: 0)
    private var isWanted = false, isOver = false, isAnew = false, news: Found?  // only behind the gate

    /// `tell` is called on the main thread.
    init(
        _ catalogue: Catalogue, _ feed: Feed, amounts file: String?, unnamed blanks: String? = nil,
        tell: @escaping (Found) -> Void
    ) {
        self.catalogue = catalogue
        self.feed = feed
        self.file = file
        self.blanks = blanks
        self.tell = tell
        let thread = Thread { [self] in
            work()
            done.signal()
        }
        // as much as the main thread has
        thread.name = "item names"
        thread.qualityOfService = .userInteractive
        thread.stackSize = 8 << 20
        thread.start()
    }

    /// While nothing is wanted the thread sleeps.
    func want(_ on: Bool) {
        gate.withLock {
            if on != isWanted {
                isWanted = on
                isAnew = true
                gate.signal()
            }
        }
    }
    /// The thread needs a quarter of a second at most, but nobody waits for ever.
    func stop() {
        gate.withLock {
            isOver = true
            gate.signal()
        }
        _ = done.wait(timeout: .now() + 1)
    }

    private func work() {
        let recogniser = Recogniser(catalogue)
        let amounts = Amounts(catalogue, file: file)
        let shop = Shop(catalogue, amounts)
        let unnamed = Unnamed(catalogue, file: blanks)
        var last: Found?
        var misses = 0
        var pictures = 0
        var late = 0.0
        var worst = 0.0
        var lists = Set<Character>()

        func hand(_ new: Found) {
            var before = last
            before?.reading.number = new.reading.number  // another picture of the same is nothing new
            guard new != before else { return }
            last = new
            let isFirst = gate.withLock {
                defer { news = new }
                return news == nil
            }
            if isFirst {
                DispatchQueue.main.async { [self] in
                    if let newest = gate.withLock({
                        defer { news = nil }
                        return news
                    }) {
                        tell(newest)
                    }
                }
            }
        }

        /// One picture, or a quarter of a second without one.
        func look() {
            let screen = last?.reading.screen ?? .none
            let width = feed.size.map { Int((720 * Double($0.width) / Double($0.height)).rounded()) } ?? 1280
            feed.want(
                recogniser.wants(width: width) + (screen == .none || screen == .shop ? shop.wants(width: width) : []),
                pause: screen == .none ? 0.1 : 0)
            var reading: Reading?
            _ = feed.next(within: 0.25) { view, details, number, taken in
                var new = recogniser.read(view)
                amounts.see(new, view, now: Double(taken) / 1e9)
                unnamed.see(recogniser.blanks, new.screen, view, now: Double(taken) / 1e9)
                if new.screen == .none, let offer = shop.read(view, details) {
                    new.screen = .shop
                    new.offer = offer
                }
                new.width = view.width
                new.number = number
                reading = new
                let age = (Double(Feed.now) - Double(taken)) / 1e6
                pictures += 1
                late += age
                worst = max(worst, age)
                lists.insert(new.screen.rawValue)
            }
            if let reading, let size = feed.size {
                misses = 0
                hand(Found(reading: reading, size: CGSize(width: size.width, height: size.height)))
            } else {
                misses += 1
                if misses == 2, var old = last {
                    old.isOld = true
                    hand(old)
                }
            }
        }

        while true {
            let (rests, over, anew) = gate.withLock {
                defer { isAnew = false }
                return (!isWanted, isOver, isAnew)
            }
            if over { break }
            // also after a moment too short for us to notice: the main thread has forgotten what it was told
            if anew {
                recogniser.reset()
                last = nil
                misses = 0
            }
            if rests {
                gate.withLock { while !isWanted && !isOver { gate.wait() } }
                continue
            }
            autoreleasepool { look() }
        }
        if pictures > 0 {
            Log.note(
                String(
                    format:
                        "item names: %d pictures read, %.1f ms after they were on the display, at most %.0f; lists seen: %@",
                    pictures, late / Double(pictures), worst, String(lists.sorted())) + unnamed.words)
        }
    }
}

/// Starts the helper and ends it again. Belongs to the background part, main thread only.
final class NamesKeeper {
    private let places: Places, program: String
    private var helper: (pid: pid_t, end: DispatchSourceProcess)?
    private var game: pid_t?, starts = 0  // of the helper, for this game
    private var language: Language?  // the one you had chosen when it was started
    var ended: () -> Void = {}  // time to look again

    init(_ places: Places, _ program: String) {
        self.places = places
        self.program = program
    }

    /// Called whenever something has happened around the game or a switch was turned. `now`: the running game.
    func follow(_ now: pid_t?) {
        if now != game {
            game = now
            starts = 0
        }
        // from a helper that could not put them away
        if now == nil, helper == nil {
            try? places.set(namesWait: false)
            _ = places.takesChoice()
        }
        guard now != nil, places.isOn(.names) else {
            starts = 0
            if let helper { kill(helper.pid, SIGTERM) }
            return
        }
        if helper != nil, places.namesLanguage != language { again() }  // a new one speaks the other language
        guard helper == nil, starts < 4 else { return }
        starts += 1
        language = places.namesLanguage
        do { watch(try startDetached([program, "--names"] + (places.practice ? ["--home", places.home] : []))) } catch {
            Log.note("item names: \(error)")
        }
    }

    /// For example when the permission has come or gone: a new helper takes the other way to the window.
    func again() {
        starts = 0
        if let helper { kill(helper.pid, SIGTERM) }
    }

    private func watch(_ pid: pid_t) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            var status: Int32 = 0
            waitpid(pid, &status, 0)  // it is on its way out already, so this takes no time
            helper?.end.cancel()
            helper = nil
            let isOver = status != 0 && starts == 4
            if isOver { try? places.set(namesWait: false) }  // nobody is left to answer the panel's button
            Log.note(
                "item names: ended, \(Session(status: status).end)\(isOver ? ". That was the last try for this game" : "")"
            )
            ended()
        }
        helper = (pid, source)
        source.resume()
        Log.note("item names: started")
    }
}
