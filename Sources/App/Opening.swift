import AppKit

/// Asks the background part to show its panel.
enum Summons {
    private static let name = Notification.Name(Known.label + ".show")
    static func send(_ places: Places) {
        DistributedNotificationCenter.default().postNotificationName(
            name, object: places.home, userInfo: nil, deliverImmediately: true)
    }
    static func listen(_ places: Places, _ answer: @escaping () -> Void) {
        DistributedNotificationCenter.default().addObserver(forName: name, object: places.home, queue: .main) { _ in
            answer()
        }
    }
}

/// What happens when you open Petit Boost. Normally the background part shows the panel under Petit Mac's icon in the
/// menu bar, and this program ends again. Only when nothing is set up yet, or when this is another copy than the one in
/// use, it shows its own part of the panel by itself, in the middle of the display.
final class Opening: NSObject, NSApplicationDelegate, Owner {
    private let model: Model, places: Places
    private let unseen: Double?  // for tests: the panel can't be seen, and the program ends after so many seconds
    private var window: PanelWindow?, watcher: Watcher?, problem: String?

    init(_ places: Places, unseen: Double? = nil) {
        self.places = places
        model = Model(places)
        self.unseen = unseen
    }

    func run() -> Never {
        guard let package = Package.current else { exit(2) }
        if isInUse(package) {
            // Before this becomes a real app, so that the one you were using stays in front.
            do {
                try freshen(package)
                handOver()
            } catch { problem = error.localizedDescription }
        }
        let app = NSApplication.shared
        app.setActivationPolicy(unseen == nil ? .accessory : .prohibited)  // no icon in the Dock
        app.delegate = self
        app.run()
        exit(0)
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        show()
        model.problem = problem
    }

    /// True for the copy in the Applications folder once everything is set up.
    private func isInUse(_ package: Package) -> Bool {
        Background(places).isSetUp && places.appFolders.contains { package.path == $0 + "/" + Package.name }
    }

    /// The background part may not run, or it may still be the one from before an update by hand.
    private func freshen(_ package: Package) throws {
        let background = Background(places)
        let item = FileManager.default.contents(atPath: places.loginItem)
        if background.running()?.build != package.build || item != (try? background.loginItem(for: package)) {
            try background.start(package)
        }
    }

    private func handOver() -> Never {
        Summons.send(places)
        print("handed over to the background part")
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))  // the message needs a moment to leave
        exit(0)
    }

    private func show() {
        model.owner = self
        model.isAlone = true
        let window = PanelWindow(unseen: unseen != nil)
        self.window = window
        window.show(model)
        window.level = .floating
        window.isMovableByWindowBackground = true
        window.escaped = { [weak self] in self?.close() }
        let room = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        window.put(under: NSPoint(x: room.midX, y: room.midY + window.frame.height / 2 + room.height / 12), in: room)
        if let unseen {
            window.orderBack(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + unseen) { [self] in
                print(
                    "panel \(Int(window.frame.width)) x \(Int(window.frame.height)), shown \(window.isVisible), in front \(PanelWindow.isAppInFront)\n\(model.report.text)"
                )
                exit(0)
            }
        } else {
            window.makeKeyAndOrderFront(nil)
        }
        watch()
    }

    private func watch() {
        watcher = Watcher(places, quiet: 0.4) { [weak self] _ in
            guard let self else { return }
            model.look()
            watcher?.watchEnd(of: Playing(places).wine)
            // in case the library never comes
            if model.report.starting { watcher?.soon("the game is starting", after: 5) }
        }
        watcher?.start()
        model.look()
    }

    // MARK: what the panel asks for

    func putRight() throws {
        guard let package = Package.current else { throw Trouble("Petit Boost must be started from its app.") }
        try Setup(places).install(from: package)
    }

    func wasPutRight() { if unseen == nil { handOver() } }

    func remove() throws { try Setup(places).remove() }
    func switched(_ fix: Fix) {}  // the background part notices by itself
    func wished() {}
    func changedLanguage() {}
    func wasRead() {}
    func close() { if !model.working { exit(0) } }
    func end() { exit(0) }
}
