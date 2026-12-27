import AppKit
import Security

/// Sets everything up and removes everything again.
struct Setup {
    let places: Places
    var layer: Layer
    var display: SavedDisplay
    var background: Background
    var tell: (String) -> Void = { _ in }  // progress in plain words

    init(_ places: Places, starter: Starter? = nil) {
        self.places = places
        layer = Layer(places)
        display = SavedDisplay(places)
        background = Background(places, starter: starter)
    }

    // MARK: setting up

    /// Returns the app that is in use from now on: a copy in the Applications folder, or this one if it is there
    /// already.
    @discardableResult func install(from source: Package) throws -> Package {
        _ = try source.library()  // refuse a damaged app before anything is changed
        // An older background part goes first, or it would react to what happens here.
        let wasRunning = background.starter.isLoaded(Known.label)
        if wasRunning { try background.stop() }
        let package: Package
        do {
            let guarded = try Guard.take(places)  // two at once would use the same temporary copy
            defer { guarded.release() }
            package = try settle(source)
            quitOldPanel()
            unlink(places.newNames)  // the app has them now
        } catch {
            if wasRunning { try? background.start() }  // the version from before, with its own login item
            throw error
        }
        var problem: Error?
        do {
            let guarded = try Guard.take(places)
            defer { guarded.release() }  // before the background part starts, which has a look of its own
            do { tell(Setup.words(try layer.install())) } catch {
                problem = error
                tell("Fixes: \(error)")
            }
            if places.isOn(.monitor) {
                do { tell(Setup.words(try display.correct())) } catch { tell("Main display: \(error)") }
            }
            // the background part starts all the same and puts them in place
        } catch {
            problem = error
            tell("Fixes: \(error)")
        }
        try background.start(package)
        tell("Helper: running.")
        if let problem { throw problem }
        return package
    }

    /// Puts the app where it can stay: login items must not point into a project or download folder.
    private func settle(_ source: Package) throws -> Package {
        let here = realPath(source.path) ?? source.path
        for folder in places.appFolders where here == (realPath(folder) ?? folder) + "/" + Package.name {
            return source
        }
        var folder = places.appFolders[0]
        if places.appFolders.count > 1, access(folder, W_OK) != 0 { folder = places.appFolders[1] }
        try makeFolder(folder)
        let target = folder + "/" + Package.name
        let new = folder + "/.Petit Boost new.app"
        let files = FileManager.default
        try? files.removeItem(atPath: new)
        do { try files.copyItem(atPath: here, toPath: new) } catch {
            throw Trouble("The app could not be copied to \(tilde(folder)) (\(error.localizedDescription))")
        }
        do {
            _ = try Package(path: new).library()
            try Setup.checkSignature(new)
            if files.fileExists(atPath: target) {
                guard renamex_np(new, target, UInt32(RENAME_SWAP)) == 0 else {
                    if errno == EPERM {
                        throw Trouble(
                            "macOS does not let Petit Boost replace the app in \(tilde(folder)). Drag the new one there yourself in the Finder and open it."
                        )
                    }
                    throw Trouble(errno, "The app in \(tilde(folder)) could not be replaced")
                }
                try? files.removeItem(atPath: new)  // the version before
            } else {
                guard rename(new, target) == 0 else {
                    throw Trouble(errno, "The app could not be put into \(tilde(folder))")
                }
            }
        } catch {
            try? files.removeItem(atPath: new)
            throw error
        }
        tell("App: copied to \(tilde(folder)).")
        return Package(path: target)
    }

    /// A panel that is still open belongs to the version that was just replaced. It is ended by force, because it does
    /// not quit while it asks something. It has nothing to save.
    private func quitOldPanel() {
        guard !places.practice else { return }
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: Known.label)
        where app.processIdentifier != getpid() { app.forceTerminate() }
    }

    private static func checkSignature(_ app: String) throws {
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: app) as CFURL, [], &code) == errSecSuccess, let code,
            SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
        else { throw Trouble("This copy of Petit Boost is damaged. Build or copy it again.") }
    }

    // MARK: removing

    /// Puts Petit Mac's original file back and removes everything that belongs to Petit Boost, except the app itself.
    /// `fromWithin`: the background part does this itself and ends afterwards.
    func remove(fromWithin: Bool = false) throws {
        try waitForWine()
        let wasRunning = !fromWithin && background.running() != nil
        let hadIcon = places.isOn(.icon)
        let couldSee = places.maySee || places.askedToSee
        if !fromWithin { try background.stop() }  // first, or it would put our library back in place
        do {
            let guarded = try Guard.take(places)
            defer { guarded.release() }
            switch try layer.remove() {
            case .restored: tell("Petit Mac's original file: put back.")
            case .unknown: tell("Petit Mac's files: not ours, left alone.")
            case .lost: tell("Petit Mac's original file: was lost. Petit Mac installs it again when you open it.")
            case .waiting: throw stillRunning()
            case .absent: tell("Petit Mac's original file: not there. Petit Mac installs it when you open it.")
            default: tell("Petit Mac's original file: in place.")
            }
        } catch {
            if wasRunning { try? background.start() }
            throw error
        }
        NamesHelper.end(places)  // it goes with the game or with the background part, but maybe only in a moment
        let files = FileManager.default
        for path in [places.loginItem, places.support, places.log, places.gameLog] + leftovers()
        where files.fileExists(atPath: path) {
            do { try files.removeItem(atPath: path) } catch {
                throw Trouble("\(tilde(path)) could not be removed (\(error.localizedDescription))")
            }
        }
        tell("Login item, settings and logs: removed.")
        if couldSee, !places.practice {
            Permission.forget()
            tell("Screen Recording permission: given back.")
        }
        if hadIcon { tell(IconHint.farewell) }
    }

    /// After the game has closed, its Wine needs a few more seconds. Waits for that, but not for a running game.
    private func waitForWine() throws {
        let end = Date().addingTimeInterval(15)
        while layer.playing(), Playing(places).game == nil, Date() < end { usleep(200_000) }
        if layer.playing() { throw stillRunning() }
    }

    private func stillRunning() -> Trouble {
        Trouble(
            Playing(places).game != nil
                ? "Quit Petit Planet first. Its files can't be put back while it runs."
                : "Something from Petit Mac is still running in the background. Quit Petit Mac, wait a moment and try again."
        )
    }

    /// What an interrupted update left behind, and what macOS may have saved for us.
    private func leftovers() -> [String] {
        let library = places.home + "/Library/"
        return places.appFolders.map { $0 + "/.Petit Boost new.app" }
            + [Known.label, Known.label + ".agent"].flatMap {
                [
                    library + "Preferences/\($0).plist", library + "Caches/\($0)", library + "HTTPStorages/\($0)",
                    library + "Saved Application State/\($0).savedState",
                ]
            }
    }

    /// Moves the app into the Trash, but only from an Applications folder. True when it is there.
    func trash(_ package: Package) -> Bool {
        guard places.appFolders.contains(where: { package.path == $0 + "/" + Package.name }) else { return false }
        if places.practice {
            try? makeFolder(places.home + "/.Trash")
            return rename(package.path, places.home + "/.Trash/" + Package.name) == 0
        }
        return (try? FileManager.default.trashItem(at: URL(fileURLWithPath: package.path), resultingItemURL: nil))
            != nil
    }

    // MARK: words

    /// The panel's last words after everything was removed. The original can have been lost long before (see Layer).
    func farewell(inTrash: Bool) -> String {
        (layer.state() == .absent
            ? "Petit Mac's own graphics file is missing. Open Petit Mac once and it installs the file again."
            : "Petit Mac has its original file back.")
            + (inTrash ? " The app is in the Trash." : " You can now throw this app away.")
    }

    static func words(_ outcome: Layer.Outcome) -> String {
        switch outcome {
        case .fine: "Fixes: in place."
        case .added: "Fixes: put in place."
        case .updated: "Fixes: updated."
        case .repaired: "Fixes: repaired."
        case .restored: "Fixes: taken out."
        case .absent: "Fixes: Petit Mac has not set up its runtime yet. They follow by themselves as soon as it has."
        case .unknown: "Fixes: this version of Petit Mac is not known to Petit Boost. Its files are left alone."
        case .waiting: "Fixes: the game or its Wine is running. They are put in place when it closes."
        case .lost:
            "Fixes: Petit Mac's own graphics file was lost. Petit Mac installs it again when you open it, and the fixes follow by themselves."
        }
    }

    static func words(_ outcome: SavedDisplay.Outcome) -> String {
        switch outcome {
        case .fine: "Main display: the game opens there."
        case .corrected(let from): "Main display: corrected, the game was set to open on \(SavedDisplay.name(from))."
        case .absent: "Main display: the game has not saved a display yet."
        case .waiting: "Main display: checked when the game closes."
        }
    }
}
