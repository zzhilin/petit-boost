import AppKit

/// Everything the panel and --status show, found by looking, never by remembering.
struct Report {
    enum Game: Equatable {
        case off
        case on(fixed: Bool)
    }

    var isSetUp = true
    var background = true  // the background part runs
    var petitMac: String? = "0.2.5"  // version of Petit Mac, nil when it is not there
    var petitMacRuns = false
    var files: PetitMac.Files? = .installed  // what Petit Mac does with the game's files
    var overlay = false  // the FPS overlay is on
    // it was turned on while playing with smoother motion and comes with the next start of the game
    var overlayWaits = false
    var namesWait = false  // the item names need you to choose the game's window in macOS' chooser
    // macOS lets us find it by ourselves; you were asked and have not answered yet
    var maySee = false, askedToSee = false
    var onlyPointed = false  // only the name of the item under the pointer
    // of the item names: the one you have chosen, nil for that of the game, and what the game uses
    var namesLanguage: Language?, gameLanguage = Language.english
    var amounts = 0  // for so many items we know how many you had
    var layer = Layer.State.boosted
    var canWrite = true
    var game = Game.off
    var starting = false  // the game has just been started, the library comes with its graphics
    var behind = false  // the game has a window, but another app is in front
    var wineRuns = false  // Petit Mac's Wine still runs, with or without the game
    var paused = false  // the library switched itself off after three failed starts
    var on: [Fix: Bool] = Dictionary(uniqueKeysWithValues: Fix.allCases.map { ($0, !$0.startsOff) })
    var display: UInt32?  // the display number the game saved
    var installed: String? = Known.gameVersion  // the version of the game Petit Mac has installed
    var build: String?  // which build of that version
    var versions = Versions()
    var findings = Findings()  // what was found out about the game, see Findings.swift
    var app: String?  // this build of Petit Boost, and of the library it brings
    var library: String?
    var hasTrials = false  // this Mac has found out something about its chip that is worth sharing

    init() {}

    init(_ places: Places) {
        let setup = Setup(places)
        let playing = Playing(places)
        isSetUp = setup.background.isSetUp
        background = setup.background.running() != nil
        let app = PetitMac.find(places)
        petitMac = app.map(PetitMac.version)
        petitMacRuns = PetitMac.isOpen(places)
        files = PetitMac.files(places)
        // closed during a download, which it notes only when it is opened again
        if files == .installing, !petitMacRuns { files = .paused }
        overlay = Overlay.isOn(places)
        layer = setup.layer.state()
        canWrite = setup.layer.isWritable
        wineRuns = !playing.isIdle
        paused = Pause.isActive(places)
        if !hasLibrary { overlay = Overlay.setting(places) }
        for fix in Fix.allCases { on[fix] = places.isOn(fix) }
        if on[.names] == true {
            // see Names/Amounts.swift
            let file =
                FileManager.default.contents(atPath: places.amounts).flatMap {
                    try? JSONSerialization.jsonObject(with: $0)
                } as? [String: Any]
            maySee = places.maySee
            askedToSee = !maySee && places.askedToSee
            onlyPointed = places.onlyPointed
            namesLanguage = places.namesLanguage
            gameLanguage = Language.game(places) ?? .mac
            amounts = (file?["items"] as? [String: Any])?.count ?? 0
        }
        display = setup.display.number()
        (installed, build, _) = Versions.record(places)
        versions = Versions.load(places)
        findings = Findings.load(places)
        self.app = Package.current?.build
        library = Package.current?.info["PetitBoostLibraryBuild"] as? String
        hasTrials = Trials(places)?.lines.isEmpty == false
        if let pid = playing.game {
            let start = Playing.started(pid)
            let active = Report.logged(places, since: start)
            let log = active == nil ? "" : Report.log(places)
            game = .on(fixed: !paused && active == true)
            behind = Together.isBehind(pid)
            overlayWaits = overlay && log.contains("\nfps overlay: comes only with the next start")
            namesWait = on[.names] == true && places.namesWait
            starting =
                active == nil && layer == .boosted && !paused
                && (start.map { Date().timeIntervalSince($0) < 60 } ?? false)
        }
    }

    /// The library starts a new log whenever the game loads it, so a log younger than the game tells whether it is
    /// active. Nil: no such log yet.
    static func logged(_ places: Places, since start: Date?) -> Bool? {
        guard let start,
            let made = (try? FileManager.default.attributesOfItem(atPath: places.gameLog))?[.modificationDate] as? Date,
            made >= start.addingTimeInterval(-1)
        else { return nil }
        // A library that paused itself writes its log too, and stays paused in that game even after "Turn Back On".
        return !log(places).contains("\npaused after failed starts")
    }

    static func log(_ places: Places) -> String { (try? String(contentsOfFile: places.gameLog, encoding: .utf8)) ?? "" }

    /// What the library really counts (safety.h): starts that ended early and not by the game's own Quit or because we
    /// asked. Stopping it by force counts too.
    private static let whyPaused =
        "The game ended in its first minute three times in a row, so Petit Boost switched itself off."

    enum Mood { case good, busy, news, attention, off }
    enum Action { case setUp, update, repair, renew, startAgain, resume }

    /// One line that says how things are, one that says what it means, and at most one thing to do about it.
    var words: (mood: Mood, title: String, detail: String, action: Action?) {
        if !isSetUp {
            return (
                .off, "Not set up yet",
                "Petit Boost adds its fixes to Petit Mac and starts a small helper when you log in.", .setUp
            )
        }
        guard petitMac != nil || petitMacRuns || isPlaying else {
            return (
                .attention, "Petit Mac is missing", "Petit Boost works together with Petit Mac. Install that first.",
                nil
            )
        }
        if case .on(let fixed) = game {
            if paused { return (.attention, "Playing without the fixes", Report.whyPaused, .resume) }
            if starting {
                return (.busy, "Petit Planet is starting", "The fixes start together with its graphics.", nil)
            }
            // For example at the first setup, when the game still runs with the library from before there was an app.
            if fixed, layer == .outdated {
                return (
                    .busy, "Playing with another version",
                    "The game was started with the fixes of another version of Petit Boost.", nil
                )
            }
            if fixed {
                return (.good, "Playing with the fixes", "Petit Planet is running and the fixes are active.", nil)
            }
            return (
                .attention, "Playing without the fixes",
                layer == .unknown
                    ? "This version of Petit Mac brings graphics files Petit Boost doesn't know, so it leaves them alone."
                    : "They start with the next launch of the game.", nil
            )
        }
        if paused { return (.attention, "The fixes are switched off", Report.whyPaused, .resume) }
        switch layer {
        case .absent:
            return (
                .attention, "Petit Mac isn't ready yet",
                "Open Petit Mac and let it install its components. The fixes follow by themselves.", nil
            )
        case .unknown:
            return (
                .attention, "Petit Mac has changed",
                "\(petitMac.map { "Version \($0)" } ?? "It") brings graphics files Petit Boost doesn't know, so the game runs without the fixes. \(Story.advice)",
                nil
            )
        case .broken:
            if wineRuns {
                return (
                    .busy, "Almost ready", "Petit Mac's files are repaired as soon as the game has closed completely.",
                    nil
                )
            }
            return (
                .attention, "Petit Mac needs a repair",
                "Its graphics file was lost. After the repair, open Petit Mac and let it install its components again.",
                .renew
            )
        case .original, .outdated, .repairable:
            if wineRuns {
                return (
                    .busy, "Almost ready", "The fixes are put in place as soon as the game has closed completely.", nil
                )
            }
            if !canWrite {
                return (
                    .attention, "Petit Mac's folder is locked",
                    "Petit Boost isn't allowed to change files there, so the game runs without the fixes. The folder is PetitMac in ~/Library/Application Support.",
                    nil
                )
            }
            if layer == .outdated {
                return (
                    .news, "An update is ready",
                    "This copy of Petit Boost brings another version of the fixes than the one in use.", .update
                )
            }
            return (.attention, "The fixes aren't in place", "Petit Mac may have replaced its files.", .repair)
        case .boosted:
            if !background {
                return (
                    .attention, "The helper isn't running",
                    "The fixes work, but nothing puts them back after a Petit Mac update.", .startAgain
                )
            }
            switch files {
            case .installing:
                return (
                    .busy, "The game is being \(installed == nil ? "installed" : "updated")",
                    "Open Petit Mac to see how far it is.", nil
                )
            case .paused: return (.busy, "The download is paused", "Open Petit Mac to go on with it.", nil)
            case .notInstalled:
                return (.busy, "The game isn't installed", "Open Petit Mac to install it. The fixes are ready.", nil)
            case .installed, nil:
                return (.good, "Ready", "The fixes start by themselves when you launch the game.", nil)
            }
        }
    }

    var isPlaying: Bool { game != .off }

    /// Our library reads our own setting for the FPS overlay. Without it only Petit Mac's own switch counts.
    var hasLibrary: Bool { !paused && [.boosted, .outdated].contains(layer) }

    /// Plain text for --status.
    var text: String {
        let w = words
        var lines = ["Petit Boost: \(w.title). \(w.detail)"]
        let state =
            switch layer {
            case .absent: "not possible yet, Petit Mac has not set up its runtime"
            case .original: "not in place"
            case .boosted: "in place"
            case .outdated: "in place, from an older version"
            case .repairable: "damaged, can be repaired"
            case .broken: "damaged, Petit Mac's original is missing"
            case .unknown: "not in place, Petit Mac's version is not known"
            }
        lines.append("Fixes: \(state)\(canWrite ? "" : " (folder is write-protected)")")
        lines.append("Helper: \(!isSetUp ? "not set up" : background ? "running" : "not running")")
        lines.append("Petit Mac: \(petitMac.map { "version \($0)" } ?? "not found")\(petitMacRuns ? ", open" : "")")
        lines.append(
            "Petit Planet: \(isPlaying ? (starting ? "starting" : game == .on(fixed: true) ? "running with \(layer == .outdated ? "another version of the fixes" : "the fixes")" : "running without the fixes") : wineRuns ? "closed, Wine is still running" : "not running")"
        )
        lines.append(
            "Version of the game: \(installed ?? "none")\(versions.newest.map { ", newest \($0)" } ?? "")\(versions.announced.map { ", announced \($0)" } ?? "")"
        )
        if on[.news] == true, isSetUp { lines.append("Checks of the game: \(newsLine)") }
        lines += stories.map { "Warning: \($0.words)" }
        lines.append("FPS overlay: \(overlayWaits ? "on from the next start of the game" : overlay ? "on" : "off")")
        for fix in Fix.shown {
            lines.append(
                "\(fix.title): \(fix == .names && namesWait ? "on, but you have to choose the game's window" : on[fix] == true ? "on" : "off")"
            )
        }
        lines.append("Saved display: \(display.map { $0 == 0 ? "the main one" : SavedDisplay.name($0) } ?? "none")")
        return lines.joined(separator: "\n")
    }

    var isGood: Bool { words.mood == .good }
}

/// The library pauses itself when the game fails to start three times in a row. It leaves a file that names its build.
enum Pause {
    private static let file = "/paused", start = "/starting"

    static func isActive(_ places: Places) -> Bool {
        guard let text = try? String(contentsOfFile: places.support + file, encoding: .utf8) else { return false }
        // A newer library gives itself a fresh chance.
        guard let build = Package.current?.info["PetitBoostLibraryBuild"] as? String else { return true }
        return text == build
    }

    static func end(_ places: Places) {
        unlink(places.support + file)
        unlink(places.support + start)
    }

    /// The game quit because we asked it to. Wine ends it at once then, so the library in it can't take its note back,
    /// and in the first minute that would count as a failed start. But a game that had drawn something did start.
    static func spare(_ places: Places, since begin: Date) {
        if LibraryLog(places, since: begin)?.stage == .draws { unlink(places.support + start) }
    }
}
