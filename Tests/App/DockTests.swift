import AppKit

/// One icon in the Dock for Petit Mac and the game.
extension SelfTest {
    func oneForBoth() throws {
        // How a program ends.
        func end(_ signal: Int32, code: Int32 = 0, fault: Bool = false) -> Together.End {
            Together.End(status: code << 8 | signal, fault: fault)
        }
        check(
            end(0) == .quit && end(SIGKILL) == .forced && end(SIGTERM) == .forced,
            "Quit, Force Quit and logging out are meant")
        check(
            [SIGSEGV, SIGABRT, SIGBUS, SIGILL, SIGTRAP].allSatisfy { end($0) == .failed("signal \($0)") }
                && end(0, code: 1) == .failed("status 1") && end(SIGKILL, fault: true) == .failed("closed by macOS"),
            "a crash is not, and neither is macOS running out of memory")

        // Petit Mac was not started by us, so its stand-ins must not be either: a shell starts them and is gone.
        func stranger(_ words: String) -> pid_t {
            pid_t(
                PetitBoost.run("/bin/sh", ["-c", "(\(words)) > /dev/null 2>&1 & echo $!"]).output.trimmingCharacters(
                    in: .whitespacesAndNewlines)) ?? 0
        }
        func seen(_ words: String, _ signal: Int32 = 0) -> Together.End? {
            let pid = stranger(words)
            var how: Together.End?
            let watch = Together.Watch(pid) { how = $0 }
            if signal != 0 { kill(pid, signal) }
            _ = wait(3) { how != nil }
            withExtendedLifetime(watch) {}
            return how
        }
        check(
            seen("sleep 0.3") == .quit && seen("sleep 0.3; exit 7") == .failed("status 7"),
            "we are told how a program ended that somebody else started")
        check(
            seen("exec sleep 20", SIGKILL) == .forced && seen("exec sleep 20", SIGTERM) == .forced
                && seen("exec sleep 20", SIGPIPE) == .failed("signal 13"), "and which signal ended it")
        let early = stranger("exit 0")
        _ = wait(1) { kill(early, 0) != 0 }
        check(Together.Watch(early) { _ in } == nil, "one that has ended already is not waited for")

        // Which program is the game.
        let p = try home("both")
        let before = Log.file
        try makeFolder(p.support)
        Log.file = p.log
        defer { Log.file = before }
        let first = try pretendGame(p)
        let wine = p.wine + "/lib/wine/x86_64-unix/wine"
        let helper = try startDetached(
            [wine, "--stand-in", #"C:\Test\PetitPlanet.exe"#], name: #"C:\windows\system32\steam.exe"#)
        started.append(helper)
        check(
            wait(3) { Playing(p).wine.count == 2 } && Playing(p).game == first,
            "the helper that starts the game is not taken for the game")
        self.end(first)
        check(Playing(p).game == helper, "but without it, the game counts as starting")
        self.end(helper)

        // Quitting.
        let ready = "Petit Boost 1.0 (x)\ndock: ready\n"
        let both = ready + "dock: Petit Mac's icon stands for both\ndock: the game has no icon of its own\n"
        func note() -> String { (try? String(contentsOfFile: p.log, encoding: .utf8)) ?? "" }
        // a game, and Wine's own way to end it, because a stand-in can't be asked to quit
        func play(_ library: String?) throws -> pid_t {
            let game = try pretendGame(p)
            let server = p.wine + "/bin/wineserver"
            // the one from last time
            if let library {
                try library.write(toFile: p.gameLog, atomically: true, encoding: .utf8)
            } else {
                try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -900)], ofItemAtPath: p.gameLog)
            }
            try "#!/bin/sh\n[ \"$1\" = -k ] && /bin/kill -9 \(game)\n".write(
                toFile: server, atomically: true, encoding: .utf8)
            chmod(server, 0o755)
            return game
        }
        func petitMac(_ pids: [pid_t]) throws {
            try pids.map(String.init).joined(separator: " ").write(
                toFile: p.home + "/petit-mac-is-open", atomically: true, encoding: .utf8)
        }
        /// Has the game ended? On a busy Mac that can take longer than the decision, which is in the log.
        func isOver(within seconds: Double) -> Bool {
            wait(seconds) { Playing(p).game == nil }
                || note().contains("so the game") && wait(8) { Playing(p).game == nil }
        }
        /// Petit Mac ends in this way while the game runs. Does the game end as well?
        func ends(_ library: String?, _ signal: Int32, busy: Bool = false, again: Bool = false) throws -> Bool {
            let game = try play(library)
            let mac = stranger("exec sleep 20")
            let next = again ? stranger("exec sleep 20") : 0
            defer {
                if again { kill(next, SIGKILL) }
                self.end(game)
            }
            try petitMac([mac])
            unlink(p.log)
            let together = Together(p)
            together.isBusy = { busy }
            together.start()
            defer { together.stop() }
            if again { try petitMac([next]) }  // the new one is there before we hear that the old one is gone
            kill(mac, signal)
            return isOver(within: 1.2)
        }
        check(
            try ends(both, SIGTERM) && note().contains("so the game"),
            "Petit Mac is closed, and the game with it: \(note().split(separator: "\n").last ?? "")")
        check(try ends(both, SIGKILL), "the same with Force Quit")
        check(try ends(both, SIGKILL, again: true), "and when Petit Mac starts itself again right away")
        // not a real crash: macOS would write a report about it each time
        check(try !ends(both, SIGPIPE) && note().contains("the game goes on"), "Petit Mac crashes: the game goes on")
        check(
            try !ends(ready + "dock: the game is on its own: Petit Mac is not open\n", SIGTERM),
            "a game that was started without Petit Mac goes on")
        check(
            try !ends(both + "dock: the game is on its own: Petit Mac has ended\n", SIGTERM),
            "a game that has lived through a crash of Petit Mac goes on")
        check(
            try !ends("Petit Boost 1.0 (x)\npointer: ready\n", SIGTERM),
            "a game with an older library, or with the switch off, goes on")
        check(try !ends(both, SIGTERM, busy: true), "when our panel is ending the game already, nobody else does")
        try p.set(.dock, on: false)
        check(
            try !ends(both, SIGTERM) && note().contains("the switch was turned off"),
            "the switch was turned off in the meantime: the game goes on")
        try p.set(.dock, on: true)

        try Layer(p).install()
        check(
            try ends(nil, SIGTERM) && ends("Petit Boost 1.0 (x)\nloaded, waiting for the first image\n", SIGTERM)
                && ends(ready, SIGTERM),
            "Petit Mac is quit while the game is only just starting: it does not come up without it")
        check(
            try !ends(ready + "dock: the game is on its own: Petit Mac is not open\n", SIGTERM)
                && !ends(
                    "Petit Boost 1.0 (x)\nloaded, waiting for the first image\nthe first image is made\n", SIGTERM),
            "but one with its own icon goes on from the start")
        check(
            try !ends(ready, SIGPIPE)
                && !ends("Petit Boost 1.0 (x)\npaused after failed starts, doing nothing\n", SIGTERM),
            "and so does one after a crash of Petit Mac, or without the fixes")

        // The library counts starts that ended within a minute, and after three in a row it switches itself off.
        let build = package.info["PetitBoostLibraryBuild"] as? String ?? "?"
        let image =
            "Petit Boost \(build)\nloaded, waiting for the first image\nthe first image is made\ntexture reads: active\n"
        // the start of a game that we end; it quits when it is asked to, or it can't be asked
        func counts(_ library: String, asks: Bool = true) throws -> Bool {
            let game =
                asks
                ? try pretend(
                    p, "lib/wine/x86_64-unix/wine", named: #"C:\Test\PetitPlanet.exe"#, "20", "0", "app", "polite")
                : try play(library)
            defer { self.end(game) }
            if asks { _ = wait(5) { NSRunningApplication(processIdentifier: game)?.isFinishedLaunching == true } }
            try library.write(toFile: p.gameLog, atomically: true, encoding: .utf8)
            try Data().write(to: URL(fileURLWithPath: p.support + "/starting"))
            try PetitMac.stopGame(p, patience: 5)
            return files.fileExists(atPath: p.support + "/starting")
        }
        check(
            try !counts(image + "fits: the game draws\n"),
            "a game that has drawn and then quits because it is asked to did not fail to start, however short it ran")
        check(
            try counts(image) && counts(image + "fits: the game draws\n", asks: false),
            "one that never drew did, and so did one that has to be closed by force")
        unlink(p.support + "/starting")

        // Petit Mac ends by its own Quit in more cases: when its icon is dragged out of the menu bar with Command, and
        // without that icon when its window is closed.
        let bar = [
            Windows.One(owner: 9, layer: Windows.icons, frame: NSRect(x: 1500, y: 1170, width: 40, height: 30)),
            Windows.One(owner: 9, layer: 24, frame: NSRect(x: 0, y: 1170, width: 2000, height: 30)),
        ]
        func quits(after clicks: (Double, Double)..., command: Bool = false, front: pid_t? = nil, playing: Bool = false)
            throws -> Bool
        {
            let game = try play(both)
            let mac = stranger("sleep 0.6")
            let t = Together(p)
            try petitMac([mac])
            defer {
                t.stop()
                self.end(game)
            }
            // the game, while you play
            let whole =
                playing
                ? [Windows.One(owner: game, layer: 26, frame: NSRect(x: 0, y: 0, width: 2000, height: 1200))] : []
            t.look = {
                Windows(
                    whole + bar
                        + [front ?? mac, mac].map {
                            Windows.One(owner: $0, layer: 0, frame: NSRect(x: 100, y: 100, width: 900, height: 600))
                        })
            }
            unlink(p.log)
            t.start()
            for (i, c) in clicks.enumerated() { t.clicked(at: NSPoint(x: c.0, y: c.1), command: command && i == 0) }
            return isOver(within: 1.6)
        }
        let red = (116.0, 684.0)
        let icon = (1510.0, 1190.0)
        let inside = (500.0, 400.0)
        check(
            try quits() && note().contains("Petit Mac was quit"), "Quit in Petit Mac's own menu ends the game as well")
        check(
            try !quits(after: red) && note().contains("the game goes on"),
            "Petit Mac ends because its window was closed with the red button: the game goes on")
        check(
            try !quits(after: icon, command: true) && note().contains("the game goes on"),
            "or because its icon was dragged out of the menu bar: the game goes on")
        check(
            try quits(after: inside, command: true) && quits(after: icon),
            "any other click means nothing, with or without Command")
        check(
            try quits(after: red, inside) && quits(after: icon, inside, command: true),
            "neither does one that was not the last")
        check(try quits(after: red, front: 1), "or one on another window that lies over it")
        check(
            try quits(after: red, playing: true) && quits(after: icon, command: true, playing: true),
            "or one in the game, which covers both while you play, and where Command is Alt")

        let game = try play(both)
        let mac = stranger("exec sleep 20")
        let copy = stranger("exec sleep 20")
        try petitMac([mac, copy])
        let two = Together(p)
        two.start()
        kill(mac, SIGTERM)
        check(!wait(0.8) { Playing(p).game == nil }, "with a second Petit Mac still open the game goes on")
        kill(copy, SIGTERM)
        check(wait(2) { Playing(p).game == nil }, "until that one is closed, too")
        two.stop()
        self.end(game)

        // The way back.
        for last in [nil, .petitMac, .game, .other] as [Together.Front?] {
            for wanted in [false, true] {
                for clicked in [false, true] {
                    if Together.leadsBack(from: last, wanted: wanted, clicked: clicked)
                        != (last == .other && !wanted && !clicked)
                    {
                        check(false, "the way back from \(String(describing: last)), \(wanted), \(clicked)")
                    }
                }
            }
        }
        var brought: [pid_t] = []
        var onWindow = false
        let playing = try play(both)
        let way = Together(p)
        way.bring = { brought.append($0) }
        way.clickedPetitMac = { onWindow }
        way.came(.petitMac)
        check(brought.isEmpty, "Petit Mac is in front at the start, and stays there")
        way.came(.game)
        way.came(.petitMac)
        check(brought.isEmpty, "from the game to Petit Mac: you want Petit Mac")
        way.came(.other)
        check(brought.isEmpty, "another app: nothing happens")
        way.came(.petitMac)
        check(brought == [playing], "from another app to Petit Mac's icon: on to the game")
        way.came(.game)
        way.came(.petitMac)
        check(brought.count == 2, "Petit Mac activates itself once more, a moment later: to the game again")
        for _ in 0..<9 {
            way.came(.game)
            way.came(.petitMac)
        }
        check(brought.count == 4, "but the two never fight over the front")
        _ = wait(1.1) { false }
        way.came(.game)
        way.came(.petitMac)
        check(brought.count == 4, "later from the game to Petit Mac: it stays")
        brought = [playing]
        onWindow = true
        way.came(.other)
        way.came(.petitMac)
        onWindow = false
        check(brought.count == 1, "from another app with a click on Petit Mac's window: it stays")
        way.wantsPetitMac()
        way.came(.other)
        way.came(.petitMac)
        check(brought.count == 1, "with Open Petit Mac in our panel: it stays")
        way.back()
        check(brought == [playing, playing], "Back to the Game in our panel works at any time")

        // Somebody without an icon was in front. When they go, macOS brings the next app that has one, so never the
        // game.
        let after = Together(p)
        after.bring = { brought.append($0) }
        after.clickedPetitMac = { false }
        brought = []
        func covered(_ by: String) {
            after.perform(
                NSSelectorFromString("activated:"),
                with: NSNotification(
                    name: NSWorkspace.didActivateApplicationNotification, object: nil,
                    userInfo: [
                        NSWorkspace.applicationUserInfoKey: NSRunningApplication.runningApplications(
                            withBundleIdentifier: by
                        ).first as Any
                    ]))
        }
        let lock = "com.apple.loginwindow"
        let menuOf = "com.apple.dock"
        for front in [.petitMac, .other] as [Together.Front] {
            after.came(.game)
            after.came(front)
            covered(lock)
            after.came(front)
        }
        check(brought.isEmpty, "the lock screen over Petit Mac or another app: that one comes back and stays")
        after.came(.game)
        covered(menuOf)
        after.came(.other)
        check(
            brought.isEmpty,
            "a menu or a question over the game, then another app: that can be what you clicked, and stays")
        after.came(.game)
        covered(menuOf)
        after.came(.petitMac)
        check(brought == [playing], "but Petit Mac means the game")
        after.came(.game)
        covered(lock)
        after.came(.other)
        check(brought.count == 2, "the lock screen over the game: back to the game, whoever macOS brings")
        after.came(.other)
        check(brought.count == 2, "but only once")
        for locked in [true, false] {
            after.screenIsLocked = { locked }
            brought = []
            after.came(.game)
            covered(lock)
            _ = wait(1.2) { false }
            after.came(.other)
            check(
                brought.isEmpty != locked,
                locked
                    ? "also when it was there for a while"
                    : "the Force Quit window belongs to the same program, but after that you choose yourself who comes")
        }

        // What you clicked last before Petit Mac came to the front. A display of 2000 x 1200 with a menu bar of 30 and
        // a Dock of 90. Petit Mac is number 7.
        let its = Windows.One(owner: 7, layer: 0, frame: NSRect(x: 100, y: 0, width: 900, height: 600))
        let over = Windows.One(owner: 8, layer: 0, frame: NSRect(x: 500, y: 200, width: 900, height: 600))
        let dock = Windows.One(owner: 10, layer: 20, frame: NSRect(x: 0, y: 0, width: 2000, height: 1200))
        let menu = [
            Windows.One(owner: 7, layer: 101, frame: NSRect(x: 1400, y: 800, width: 276, height: 360)),
            Windows.One(owner: 10, layer: 101, frame: NSRect(x: 1700, y: 90, width: 200, height: 160)),
        ]
        func leads(_ clicks: (Double, Double)...) -> Bool {
            brought = []
            let t = Together(p)
            t.bring = { brought.append($0) }
            t.petitMac = { [7] }
            t.look = { Windows(menu + bar + [dock, over, its]) }
            t.free = { [NSRect(x: 0, y: 90, width: 2000, height: 1080)] }
            t.came(.other)
            for c in clicks { t.clicked(at: NSPoint(x: c.0, y: c.1)) }
            t.came(.petitMac)
            return brought == [playing]
        }
        check(
            leads() && leads((1700, 40)) && leads((600, 40)),
            "Command-Tab, or a click in the Dock, also where Petit Mac's window lies under it: on to the game")
        check(!leads((200, 300)), "a click on Petit Mac's window is meant for Petit Mac")
        check(
            !leads((1500, 900)) && !leads((1510, 1190)) && !leads((1750, 200)),
            "and so is one on its own menu, on its icon in the menu bar or in the menu of its icon in the Dock")
        check(leads((600, 300)), "one on another app's window is not")
        check(leads((200, 300), (600, 40)), "only the last click counts")
        self.end(playing)
        brought = []
        for (library, name) in [
            (ready, "a game without a window yet"),
            (both + "dock: the game is on its own: Petit Mac has ended\n", "a game with its own icon"),
            ("Petit Boost 1.0 (x)\n", "a game with an older library"),
        ] {
            let other = try play(library)
            let t = Together(p)
            t.bring = { brought.append($0) }
            t.came(.other)
            t.came(.petitMac)
            self.end(other)
            check(brought.isEmpty, "\(name): Petit Mac stays in front")
        }
        let none = Together(p)
        none.bring = { brought.append($0) }
        none.came(.other)
        none.came(.petitMac)
        none.back()
        check(brought.isEmpty, "without a game nothing happens")
        NSApplication.shared.setActivationPolicy(.prohibited)
        check(!Together.isBehind(getpid()), "a program that is no app yet is not behind anything")

        // The background part puts it together, and notices a game without an icon.
        try Data().write(to: URL(fileURLWithPath: p.loginItem))
        try petitMac([])
        unlink(p.log)
        let agent = Agent(p, package, unseen: 1000)
        agent.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        _ = wait(2) { note().contains("Fixes") }
        let last = try startDetached([wine, "--stand-in", "app"], name: #"C:\Test\PetitPlanet.exe"#)
        started.append(last)
        check(
            wait(5) { note().contains("the game or its Wine runs") },
            "the background part notices a game without an icon in the Dock")
        try both.write(toFile: p.gameLog, atomically: true, encoding: .utf8)
        try "#!/bin/sh\n/bin/kill -9 \(last)\n".write(
            toFile: p.wine + "/bin/wineserver", atomically: true, encoding: .utf8)
        let one = stranger("exec sleep 20")
        try petitMac([one])
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.didLaunchApplicationNotification, object: NSWorkspace.shared,
            userInfo: [NSWorkspace.applicationUserInfoKey: Pretend()])
        _ = wait(1) { false }
        kill(one, SIGTERM)
        check(
            wait(8) { kill(last, 0) != 0 || Playing(p).game == nil }
                && note().components(separatedBy: "so the game").count == 2,
            "and ends it with Petit Mac, once: \(note().split(separator: "\n").first { $0.contains("so the game") } ?? "nothing")"
        )
        check(wait(6) { note().contains("the game has closed") }, "after that it goes on as after any game")
        agent.menu?.close()
        var gone = false
        DispatchQueue.global().async {
            try? agent.remove()
            DispatchQueue.main.async { gone = true }
        }
        _ = wait(10) { gone }
    }
}
