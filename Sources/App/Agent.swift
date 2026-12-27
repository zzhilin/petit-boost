import AppKit

/// The background part. It starts at login and keeps everything in place: our library in Petit Mac's folder, and the
/// saved display. It shows the panel when you click Petit Mac's icon in the menu bar, and watches for new versions of
/// the game. It starts the helper for the item names with the game, if you want them. It sleeps until something
/// happens, and never touches a file while the game or its Wine runs. While Petit Mac, the game or the panel is open,
/// macOS also tells it where you click in other apps. It keeps nothing of that.
final class Agent: NSObject, NSApplicationDelegate, Owner {
    private let places: Places, package: Package
    // for tests: the panel can't be seen, and the program tells about it after so many seconds
    private let unseen: Double?
    private var watcher: Watcher?
    private lazy var together = Together(places)
    private lazy var names = NamesKeeper(places, package.background)
    private lazy var permission = Permission(places, package.background)
    private var lock: Int32 = -1, said = "", tries = 0, waiting = false, thrownAway = false, leaving = false
    private var bundle: DispatchSourceFileSystemObject?, record: DispatchSourceFileSystemObject?
    private(set) var menu: MenuBar?  // nil in a stand-in home, unless a test wants it
    private var steadyWasOn: Bool?  // the switch for our own icon, when we last looked
    private var usedSwitch = false  // you clicked it just now
    private var news: Newsroom!, notifier: Notifier?
    private var isPutAside = false  // the news, because you went on to another app

    init(_ places: Places, _ package: Package, unseen: Double? = nil) {
        self.places = places
        self.package = package
        self.unseen = unseen
    }

    /// Runs until the program is stopped.
    func run() -> Never {
        // everything was removed, or another one is running
        guard Background(places).isSetUp, let lock = Background(places).claim() else { exit(0) }
        self.lock = lock
        Log.file = places.log
        Log.note("background part \(package.version) (\(package.build)) started")
        let quietly = places.practice && unseen == nil
        if quietly {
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

    /// macOS can open the background part instead of the app, because both have the same name.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        menu?.open(.main)
        return false
    }

    private func begin() {
        news = Newsroom(places)
        forget()
        _ = places.takesWish()  // an old click: macOS must not ask when nobody expects it
        if !places.practice || unseen != nil { addMenu() }
        startWatching()
        watchOurApp()
        check("start")
        news.start()
        Background.announce(lock, build: package.build)  // from now on we count as running
        if let unseen { DispatchQueue.main.asyncAfter(deadline: .now() + unseen) { [self] in tellTest() } }
    }

    private func startWatching() {
        let watcher = Watcher(places) { [weak self] why in self?.check(why) }
        watcher.petitMac = { [weak self] opened in
            guard let self else { return }
            // you have not answered yet
            if isPutAside {
                isPutAside = false
                news.cutShort()
            }
            if opened {
                news.petitMacOpened()
            } else {
                notifier?.look()
                news.lookNow()
            }
        }
        // the news opened by itself, so it must not lie over other apps. It comes back with Petit Mac
        watcher.elsewhere = { [weak self] in
            guard let self, let menu, menu.model.page == .news else { return }
            isPutAside = true
            menu.leave()
        }
        watcher.start()
        self.watcher = watcher
        together.isBusy = { [weak self] in self?.menu?.model.working == true }
        together.start()
        names.ended = { [weak self] in self?.watcher?.soon("the item names ended", after: 1) }
        permission.changed = { [weak self] isGiven in
            guard let self, !leaving else { return }
            if Playing(places).itself != nil { names.again() } else if isGiven { permission.tryOut() }
            refresh()
        }
        if places.isOn(.names) || places.maySee { permission.look() }  // an update can have ended it
    }

    private func check(_ why: String) {
        guard !leaving else { return }
        together.follow()
        defer { refresh() }
        watchRecord()
        wished()
        let playing = Playing(places)
        watcher?.watchEnd(of: playing.wine)
        self.news.follow(playing)  // how did this start of the game go?
        names.follow(thrownAway ? nil : playing.itself)
        guard playing.isIdle else {
            if !waiting {
                waiting = true
                Log.note("the game or its Wine runs; hands off until it has closed")
                if case .icon = menu?.model.page { menu?.leave() }  // not in the way of the game
            }
            // not in the way of the game
            if menu?.model.page == .news {
                menu?.leave()
                self.news.cutShort()
            }
            return
        }
        if waiting {
            waiting = false
            Log.note("the game has closed")
            DispatchQueue.main.async { [weak self] in self?.news.lookNow() }
        }
        if thrownAway {
            removeEverything()
            return
        }
        // somebody deleted our folder
        if !FileManager.default.fileExists(atPath: places.agentLock), let new = Background(places).claim() {
            Darwin.close(lock)
            lock = new
            Background.announce(lock, build: package.build)
        }
        var again = false
        var news: [String] = []
        do {
            let guarded = try Guard.take(places, patience: 0.2)
            defer { guarded.release() }
            do {
                let outcome = try Layer(places).install()
                if outcome != .fine { news.append(Setup.words(outcome)) }
                again = outcome == .waiting
            } catch {
                news.append("Fixes: \(error)")
                again = true
            }
            if places.isOn(.monitor) {
                do {
                    let outcome = try SavedDisplay(places).correct()
                    if case .corrected = outcome { news.append(Setup.words(outcome)) }
                } catch {
                    news.append("Main display: \(error)")
                    again = true
                }
            }
        } catch {
            again = true
            news.append("\(error)")
        }

        let text = news.joined(separator: " ")
        // the same news is told once
        if text != said {
            said = text
            if !text.isEmpty { Log.note(text) }
        }
        // Petit Mac may have brought another graphics layer or another Wine, and then Play is the next click
        if why == "files changed" { self.news.gameChanged() }
        tries = again ? tries + 1 : 0
        if again, tries <= 5 { watcher?.soon("another try", after: Double(tries) * 2) }  // then wait for the next event
    }

    // MARK: the panel

    private func addMenu() {
        let model = Model(places)
        model.owner = self
        model.backToGame = { [weak self] in self?.together.back() }
        model.wantsPetitMac = { [weak self] in self?.together.wantsPetitMac() }
        let menu = MenuBar(model, unseen: unseen != nil)
        self.menu = menu
        news.popUp = { [weak menu] in menu?.open(.news) }
        // that page has no room for news, so it comes right after it
        news.isBusy = { [weak menu] in if case .icon = menu?.model.page { true } else { false } }
        menu.closed = { [weak self] in DispatchQueue.main.async { self?.news.tell() } }
        news.changed = { [weak self] in self?.refresh() }
        // our panel shows the news too
        news.petitMacIsInFront = { [places, weak menu] in menu?.isOpen == true || PetitMac.isInFront(places) }
        menu.say = { Log.note($0) }
        menu.heard = { [weak self] in self?.together.clicked(at: $0, command: $1) }
        menu.opened = { [weak self] in
            guard let self else { return }
            notifier?.look()
            news.lookNow()
            if places.isOn(.names) { permission.look() }
        }
        Summons.listen(places) { [weak menu] in menu?.open(.main) }
        guard !places.practice else { return }  // tests must not make macOS ask for permission
        let notifier = Notifier()
        self.notifier = notifier
        news.notify = { [weak notifier] in notifier?.tell($0) }
        news.canNotify = { [weak notifier] in notifier?.isBlocked == false }
        notifier.opened = { [weak menu] in menu?.open(.main) }
        notifier.changed = { [weak self] in
            self?.refresh()
            self?.news.tell()
        }
        if places.isOn(.news) { notifier.start() }
    }

    /// Listens for clicks on Petit Mac's icon while that is there, and brings an open panel up to date.
    private func refresh() {
        guard let menu else { return }
        menu.model.notificationsBlocked = notifier?.isBlocked ?? false
        menu.watch(PetitMac.isOpen(places))
        showSteadyIcon(menu)
        guard menu.isOpen else { return }
        menu.model.look()
        // in case the library never comes
        if menu.model.report.starting { watcher?.soon("the game is starting", after: 5) }
    }

    /// Our own icon is there as long as Petit Mac's would be: while Petit Mac or the game is open. The switch can also
    /// be turned by another copy of the app, or by hand.
    private func showSteadyIcon(_ menu: MenuBar) {
        guard !leaving else { return }
        let isOn = SteadyIcon.isPossible && places.isOn(.icon)
        let before = steadyWasOn
        steadyWasOn = isOn
        menu.showOurs(isOn && (PetitMac.isOpen(places) || Playing(places).game != nil))
        // nothing opens by itself when only the file has changed
        if let before, before != isOn, usedSwitch { menu.explainOurs(isOn) }
        usedSwitch = false
    }

    func putRight() throws {
        let background = Background(places)
        // for example after a removal that stopped halfway
        if !background.isSetUp {
            try background.loginItem(for: package).write(to: URL(fileURLWithPath: places.loginItem), options: .atomic)
        }
        let guarded = try Guard.take(places)
        defer { guarded.release() }
        switch try Layer(places).install() {
        case .waiting:
            throw Trouble("The game has not closed completely yet. The fixes are put in place as soon as it has.")
        default: break  // also when the original was lost: the panel then says what to do
        }
    }

    func wasPutRight() { check("you asked for it") }

    func remove() throws {
        // or we would put everything back
        DispatchQueue.main.sync {
            leaving = true
            permission.isStopped = true
            watcher?.stop()
            together.stop()
        }
        do { try Setup(places).remove(fromWithin: true) } catch {
            DispatchQueue.main.sync {
                leaving = false
                permission.isStopped = false
                startWatching()
                check("nothing was removed")
            }
            throw error
        }
        notifier?.clear()
        // even if nobody closes the panel
        DispatchQueue.main.async {
            Log.file = nil
            self.menu?.showOurs(false)
            self.forget()
            DispatchQueue.main.asyncAfter(deadline: .now() + 300) { self.end() }
        }
    }

    func switched(_ fix: Fix) {
        if fix == .monitor { check("a switch was changed") }
        if fix == .news, places.isOn(.news) {
            notifier?.start()
            news.look(ifOlderThan: 60)
        }
        if fix == .icon {
            usedSwitch = true
            refresh()
        }
        if fix == .names {
            let game = Playing(places).itself
            // macOS' chooser opens, and nothing of ours may be in its way
            if game != nil, places.isOn(.names) {
                try? places.chooseWindow()
                close()
            }
            names.follow(game)
        }
    }

    /// The watcher does not tell of what this program itself has written, and our panel belongs to it. From another
    /// copy of the app it comes with `check`.
    func wished() { if places.takesWish() { permission.ask() } }
    func changedLanguage() { names.follow(Playing(places).itself) }

    func wasRead() { if menu?.model.page == .news { close() } else { refresh() } }

    func close() { menu?.leave() }
    func end() {
        forget()
        exit(0)
    }

    /// What macOS kept for an icon of ours. It would leave a file behind. While you use the steady icon, its place is
    /// in there, and it is written down once more when the icon goes.
    private func forget() {
        guard !places.isOn(.icon), let id = Bundle.main.bundleIdentifier else { return }
        let file = places.home + "/Library/Preferences/\(id).plist"
        guard FileManager.default.fileExists(atPath: file) else { return }
        if !places.practice {
            UserDefaults.standard.removePersistentDomain(forName: id)
            CFPreferencesAppSynchronize(id as CFString)
        }
        unlink(file)
    }

    private func tellTest() {
        guard let menu else { return }
        // by the app, which was opened in the meantime, or by news
        print("asked for \(menu.isOpen), page \(menu.model.page)")
        menu.open(.main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            let size = menu.frame?.size ?? .zero
            print(
                "panel \(Int(size.width)) x \(Int(size.height)), open \(menu.isOpen), in front \(PanelWindow.isAppInFront)\n\(menu.model.report.text)"
            )
            menu.close()
            exit(0)
        }
    }

    // MARK: what happens around us

    /// Petit Mac notes in one file which version of the game it has installed, and in another one its settings. It
    /// replaces these files each time, so we watch their folder.
    private func watchRecord() {
        guard record == nil, let f = openFile(places.petitMac, O_EVTONLY | O_CLOEXEC) else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: f, eventMask: [.write, .rename, .delete], queue: .main)
        var known = Versions.record(places)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            // looked for again at the next event
            if !source.data.isDisjoint(with: [.rename, .delete]) {
                source.cancel()
                record = nil
                return
            }
            _ = Overlay.isOn(places)  // our own setting ends when you change Petit Mac's
            let now = Versions.record(places)
            if now != known {
                known = now
                news.gameChanged()
            }
            if menu?.isOpen == true { refresh() }
        }
        source.setCancelHandler { Darwin.close(f) }
        source.resume()
        record = source
    }

    /// Notices when the app is thrown away or replaced. Into the Trash means: remove everything. Replaced by a new
    /// version means: start again as that one.
    private func watchOurApp() {
        guard let f = openFile(package.path, O_EVTONLY | O_CLOEXEC) else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: f, eventMask: [.rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            // give a replacement time to arrive
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.appMoved(f) }
        }
        source.resume()
        bundle = source
    }

    private func appMoved(_ f: Int32) {
        guard !leaving else { return }
        if FileManager.default.fileExists(atPath: package.background) {
            Log.note("the app was replaced; starting again as the new one")
            exit(1)  // the login item starts it again
        }
        var b = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let now = fcntl(f, F_GETPATH, &b) == 0 ? String(cString: b) : ""
        guard now.contains("/.Trash/") || now.contains("/.Trashes/") else { return }
        thrownAway = true
        check("the app was put into the Trash")
    }

    private func removeEverything() {
        Log.note("the app was put into the Trash; removing everything it set up")
        let hadIcon = SteadyIcon.isPossible && places.isOn(.icon)
        do { try Setup(places).remove(fromWithin: true) } catch {  // `thrownAway` stays, so the next look tries again
            Log.note("\(error)")
            tries += 1
            if tries <= 5 { watcher?.soon("another try", after: Double(tries) * 60) }
            return
        }
        watcher?.stop()
        together.stop()
        menu?.showOurs(false)
        notifier?.clear()
        forget()  // in this order
        if hadIcon, let menu {  // Petit Mac's icon can be hidden, and then there is none any more
            leaving = true
            Log.file = nil  // nothing is written any more
            menu.close()
            menu.open(.gone("Petit Boost is removed. " + IconHint.farewell))
            DispatchQueue.main.asyncAfter(deadline: .now() + 300) { self.end() }  // even if nobody closes the panel
            return
        }
        exit(0)  // a clean end, so the login item is not started again
    }
}
