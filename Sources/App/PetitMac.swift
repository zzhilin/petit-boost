import AppKit

/// Petit Mac, as far as it can be seen and asked from outside.
enum PetitMac {
    static func find(_ places: Places) -> URL? {
        if places.practice {
            let app = places.home + "/Applications/PetitMac.app"
            return FileManager.default.fileExists(atPath: app) ? URL(fileURLWithPath: app) : nil
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: Known.petitMacID)
    }

    static func version(_ app: URL) -> String {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"]
            as? String ?? "unknown"
    }

    private static var running: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: Known.petitMacID)
    }
    static func programs(_ places: Places) -> Set<pid_t> {
        guard places.practice else { return Set(running.map(\.processIdentifier)) }
        // the tests write a number into it
        return Set(
            ((try? String(contentsOfFile: places.home + "/petit-mac-is-open", encoding: .utf8)) ?? "").split(
                separator: " "
            ).compactMap { pid_t($0) })
    }

    static func isOpen(_ places: Places) -> Bool {
        places.practice ? FileManager.default.fileExists(atPath: places.home + "/petit-mac-is-open") : !running.isEmpty
    }

    /// It is the app you are using.
    static func isInFront(_ places: Places) -> Bool {
        places.practice
            ? FileManager.default.fileExists(atPath: places.home + "/petit-mac-is-in-front")
            : NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Known.petitMacID
    }

    /// What it does with the game's files, from its own notes.
    enum Files: String { case notInstalled, installing, paused, installed }
    static func files(_ places: Places) -> Files? {
        // its first note comes with the first download
        guard
            let record = FileManager.default.contents(atPath: places.gameRecord).flatMap({
                try? JSONSerialization.jsonObject(with: $0)
            }) as? [String: Any]
        else { return .notInstalled }
        return (record["status"] as? String).flatMap(Files.init)
    }

    /// Like Quit in its own menu. A game that runs goes on without it.
    static func quit(_ places: Places) {
        if places.practice { unlink(places.home + "/petit-mac-is-open") } else { running.forEach { $0.terminate() } }
    }

    /// Asks the game to quit, like Quit in the menu bar. If it doesn't answer, Wine ends all of its programs, as Stop
    /// Game in Petit Mac's own menu does. Not on the main thread, because this can take a while.
    static func stopGame(_ places: Places, patience: Double = 12) throws {
        func isGone(within seconds: Double) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Playing(places).game != nil {
                if Date() > end { return false }
                usleep(200_000)
            }
            return true
        }
        guard let game = Playing(places).game else { return }
        let start = Playing.started(game) ?? .distantFuture
        if NSRunningApplication(processIdentifier: game)?.terminate() == true, isGone(within: patience) {
            Pause.spare(places, since: start)
            return
        }
        let folders = [
            places.wine + "/lib", places.wine + "/lib64", places.runtime + "/Frameworks",
            places.runtime + "/Frameworks/GStreamer.framework/Libraries", "/usr/lib",
        ]
        let answer = run(
            places.wine + "/bin/wineserver", ["-k"],
            environment: [
                "WINEPREFIX": places.windowsFolder, "SikarugirAppWine11": "1",
                "DYLD_FALLBACK_LIBRARY_PATH": folders.joined(separator: ":"), "PATH": "/usr/bin:/bin",
            ])
        guard isGone(within: 5) else {
            throw Trouble(
                "The game did not stop.\(answer.output.isEmpty ? "" : " Wine says: \(answer.output.prefix(120))")")
        }
    }
}

/// The FPS overlay, which is a part of macOS. Petit Mac has a switch for it, but reads its settings only when it is
/// opened, so changing them from outside would do nothing. Ours is kept in a small file instead, which our library
/// reads. It counts only as long as Petit Mac's own switch stays as it was: when you change that one, you mean it.
enum Overlay {
    /// The file holds two digits: what you want, and what Petit Mac's switch said at that time.
    static func isOn(_ places: Places) -> Bool {
        let theirs = setting(places)
        guard
            let note = FileManager.default.contents(atPath: places.overlay).map({ String(decoding: $0, as: UTF8.self) })
        else { return theirs }
        if note == "1 0" || note == "0 1", note.hasSuffix(theirs ? "1" : "0") { return note.hasPrefix("1") }
        unlink(places.overlay)
        return theirs
    }

    static func set(_ places: Places, on: Bool) throws {
        let theirs = setting(places)
        if on == theirs {
            if unlink(places.overlay) != 0, errno != ENOENT { throw Trouble(errno, "The switch could not be saved") }
        } else {
            try makeFolder(places.support)
            do {
                try Data((on ? "1 0" : "0 1").utf8).write(to: URL(fileURLWithPath: places.overlay), options: .atomic)
            } catch { throw Trouble("The switch could not be saved: \(error.localizedDescription)") }
        }
    }

    /// What Petit Mac's own switch says.
    static func setting(_ places: Places) -> Bool {
        let all =
            FileManager.default.contents(atPath: places.petitMacSettings).flatMap {
                try? JSONSerialization.jsonObject(with: $0)
            } as? [String: Any]
        return all?["enableMetalHUD"] as? Bool ?? false
    }
}
