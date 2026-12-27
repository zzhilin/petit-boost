import AppKit

/// Tries everything out in stand-in home folders. Nothing real is touched: no launchd, no login item, no real folder.
/// A small random file plays Petit Mac's graphics file, copies of this program play the game and Wine's server.
final class SelfTest {
    struct PowerCut: Error {}
    let base: String
    let package: Package
    var only: String?  // runs just the test with this name
    var failed = 0, passed = 0, started: [pid_t] = []
    let files = FileManager.default

    init(in folder: String?) {
        guard let p = Package.current else { quit("Start this from the app.", 2) }
        package = p
        base = (folder.flatMap(realPath) ?? realPath(NSTemporaryDirectory())!) + "/petit-boost-test-\(getpid())"
    }

    private var tests: [(String, () throws -> Void)] {
        [
            ("fresh install", freshInstall), ("installing again changes nothing", installAgain),
            ("an older library is replaced", olderLibrary), ("a new version of the app", newVersion),
            ("Petit Mac replaces its folder", petitMacUpdate), ("Petit Mac is set up only later", petitMacLater),
            ("an unknown version is left alone", unknownVersion),
            ("damaged files are repaired", damagedFiles), ("power cut at every step", powerCuts),
            ("killed at random moments", killed),
            ("the game is running", gameRuns), ("only Wine's server is running", wineserverRuns),
            ("the game starts at the last moment", lastMoment),
            ("Petit Mac works on the same files", sameMoment), ("the saved display", savedDisplay),
            ("write-protected folder", readOnly),
            ("switches", switches), ("removal", removal), ("launchd is asked the right things", launchd),
            ("the app is thrown away", thrownAway), ("commands", commandLine), ("the panel", panel),
            ("the words fit the situation", words),
            ("Petit Mac's icon opens the panel", oneIcon), ("the icon on the other display", otherDisplay),
            ("what Petit Mac's own menu could do", petitMacsMenu),
            ("versions of the game", versions), ("asking in the network never makes macOS ask you", quietQuestions),
            ("when the news is told", newsroom), ("no news gets lost", newsroomAgain),
            ("the background part tells the news", newsFromTheBackground),
            ("Petit Mac is opened and closed", petitMacComes),
            ("one icon in the Dock for both", oneForBoth),
            ("the lists in program files", programLists), ("an updated game is checked", updatedGame),
            ("reports of other players", otherPlayers),
            ("how a start of the game went", starts), ("speedups after an update", speedups), ("the report", letter),
            ("what a new chip has found out", newChip),
            ("our own steady icon", steadyIcon), ("one window holds the whole menu bar", steadyIconInOneWindow),
            ("the steady icon comes and goes", steadyIconComes),
            ("the helper for the item names", namesHelper),
        ] + nameTests
    }

    /// The names of all tests, one per line.
    func list() -> Int32 {
        print(tests.map(\.0).joined(separator: "\n"))
        return 0
    }

    func run() -> Int32 {
        defer { cleanUp() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 600) { [self] in  // nothing here may run for ever
            print("  FAIL stopped after ten minutes")
            endPrograms()
            exit(1)
        }
        for (name, test) in tests where only == nil || name == only {
            print("\n\(name)")
            let before = failed
            do { try test() } catch { check(false, "stopped by: \(error)") }
            if failed > before {  // show what the background part noted
                for home in names(base) {
                    (try? String(contentsOfFile: "\(base)/\(home)/Library/Logs/PetitBoost.log", encoding: .utf8)).map {
                        print("       log of \(home):\n\($0)")
                    }
                }
            }
            endPrograms()
            tool("/bin/chmod", ["-R", "u+rwx", base])
            try? files.removeItem(atPath: base)
        }
        print("\nafterwards")
        check(
            programs(base).isEmpty && !files.fileExists(atPath: base), "no program and no file of these tests is left")
        check(forgetApps(), "macOS has forgotten the test copies of the app")
        print("\n\(passed) checks passed, \(failed) failed")
        return failed == 0 ? 0 : 1
    }

    // MARK: tools

    func check(_ ok: Bool, _ what: String) {
        if ok { passed += 1 } else { failed += 1 }
        print("  \(ok ? "ok  " : "FAIL") \(what)")
    }

    func wait(_ seconds: Double, until done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if done() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return done()
    }

    func cleanUp() {
        endPrograms()
        try? files.removeItem(atPath: base)
    }

    func tool(_ path: String, _ words: [String]) { _ = PetitBoost.run(path, words) }

    /// Every program that was started from a test folder. When its file is gone macOS no longer knows its path, but it
    /// still knows the words it was started with.
    func programs(_ folder: String) -> [pid_t] {
        Playing.everyone().filter { pid in
            pid != getpid()
                && (Playing.path(pid)?.hasPrefix(folder + "/") == true
                    || Playing.arguments(pid).first?.hasPrefix(folder + "/") == true)
        }
    }

    /// Ends them. They were all started here.
    func endPrograms() {
        programs(base).forEach { kill($0, SIGKILL) }
        started.forEach { waitpid($0, nil, 0) }
        started = []
        _ = wait(3) { self.programs(base).isEmpty }
    }

    /// macOS remembers every app whose programs have run (LaunchServices). Without this, dozens of entries for test
    /// copies that no longer exist would pile up there. True when none is left.
    func forgetApps() -> Bool {
        let tool =
            "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        func known() -> [String] {
            let lines = PetitBoost.run(tool, ["-dump"], limit: 60).output.split(separator: "\n").filter {
                $0.hasPrefix("path: ") && $0.contains(" " + base + "/")
            }
            return Array(
                Set(
                    lines.compactMap { line in
                        guard let from = line.range(of: base + "/")?.lowerBound,
                            let to = line.range(of: " (0x", options: .backwards)?.lowerBound
                        else { return nil }
                        return String(line[from..<to])
                    }))
        }
        let list = known()
        for i in stride(from: 0, to: list.count, by: 50) {
            _ = PetitBoost.run(tool, ["-u"] + list[i..<min(i + 50, list.count)])
        }
        print("       \(list.count) entries taken back")
        return list.isEmpty || known().isEmpty
    }

    static let registry = """
        WINE REGISTRY Version 2
        ;; All keys relative to REGISTRY\\\\User\\\\S-1-5-21-0-0-0-1000

        #arch=win64

        [Software\\\\miHoYo\\\\PetitPlanetOther] 1798141387
        "UnitySelectMonitor_h17969598"=dword:00000007

        [Software\\\\miHoYo\\\\PetitPlanet] 1798141387
        #time=1dd93deffe9183e
        "GeneralLocalData_h1"=hex:7b,0d,0a,20,20,22,53,61,76,65,44,61,74,\\
          61,49,74,65,6d,73,22,3a,20,5b,0d,0a
        "Screenmanager Resolution Width_h182942802"=dword:00000a00
        "UnitySelectMonitor_h17969598"=dword:00000001
        "Zeta"="x"

        [Software\\\\miHoYoSDK] 1798124629
        "UnitySelectMonitor_h17969598"=dword:00000003

        """

    /// Makes a stand-in home with the parts of Petit Mac that matter here.
    func home(_ name: String) throws -> Places {
        let h = base + "/" + name
        try? files.removeItem(atPath: h)
        try makeFolder(h)
        let p = Places(practiceHome: h)
        for f in [
            p.runtime + "/wswine.bundle/bin", p.runtime + "/wswine.bundle/lib/wine/x86_64-unix",
            p.windowsFolder + "/drive_c", p.loginItems, p.logs, h + "/Applications/PetitMac.app/Contents",
            h + "/Games/Petit Planet",
        ] { try makeFolder(f) }
        try layerFolder(p, at: p.runtime + "/dxmt", SelfTest.original)
        try Data(SelfTest.registry.utf8).write(to: URL(fileURLWithPath: p.windowsFolder + "/user.reg"))
        try Data("system".utf8).write(to: URL(fileURLWithPath: p.windowsFolder + "/system.reg"))
        try Data("not touched".utf8).write(to: URL(fileURLWithPath: h + "/Games/Petit Planet/PetitPlanet.exe"))
        try playedVersion(p, "1.0.0")
        (["CFBundleShortVersionString": "0.2.5"] as NSDictionary).write(
            toFile: h + "/Applications/PetitMac.app/Contents/Info.plist", atomically: true)
        try "\(SelfTest.original.count) \(hex(SelfTest.original)) v-test".write(
            toFile: h + "/stand-in-original", atomically: true, encoding: .utf8)
        return p
    }

    /// What Petit Mac notes about the game, written the way it does.
    func playedVersion(_ p: Places, _ version: String?) throws {
        var record: [String: Any] = [
            "installDirectoryPath": p.home + "/Games/Petit Planet",
            "status": version == nil ? "notInstalled" : "installed", "totalPlaySeconds": 12.5,
        ]
        record["installedVersion"] = version
        try JSONSerialization.data(withJSONObject: record, options: .prettyPrinted).write(
            to: URL(fileURLWithPath: p.gameRecord), options: .atomic)
    }

    func layerFolder(_ p: Places, at folder: String, _ file: Data) throws {
        try makeFolder(folder + "/wine/x86_64-unix")
        try makeFolder(folder + "/wine/x86_64-windows")
        try file.write(to: URL(fileURLWithPath: folder + "/wine/x86_64-unix/winemetal.so"))
        try Data("windows part".utf8).write(to: URL(fileURLWithPath: folder + "/wine/x86_64-windows/d3d11.dll"))
        try "v-test\n".write(toFile: folder + "/version", atomically: true, encoding: .utf8)
    }

    /// Exchanges the graphics layer the way Petit Mac 0.2.5 does it (RuntimeManager.replaceDirectorySafely).
    func petitMacReplaces(_ p: Places, with file: Data) throws {
        let id = UUID().uuidString
        let staged = p.runtime + "/.staging-libs-\(id)"
        let old = p.runtime + "/.dxmt.backup-\(id)"
        try layerFolder(p, at: staged + "/dxmt", file)
        try files.moveItem(atPath: p.runtime + "/dxmt", toPath: old)
        try files.moveItem(atPath: staged + "/dxmt", toPath: p.runtime + "/dxmt")
        try files.removeItem(atPath: old)
        try files.removeItem(atPath: staged)
    }

    static let original: Data = {  // random, but the same every time
        var x: UInt64 = 88_172_645_463_325_252
        return Data(
            (0..<1_500_000).map { _ in
                x ^= x << 13
                x ^= x >> 7
                x ^= x << 17
                return UInt8(truncatingIfNeeded: x)
            })
    }()
    lazy var ours: Data = files.contents(atPath: package.libraryFile)!
    lazy var older: Data = {
        var d = ours
        d[d.count - 1] ^= 1
        return d
    }()
    lazy var unknown: Data = {  // a complete library that is not ours
        var d = ours
        while let r = d.range(of: Data("winemetal_real.so".utf8)) {
            d.replaceSubrange(r, with: Data("winemetal_else.so".utf8))
        }
        return d
    }()

    func front(_ p: Places) -> Data? { files.contents(atPath: p.layer + "/winemetal.so") }
    func kept(_ p: Places) -> Data? { files.contents(atPath: p.layer + "/winemetal_real.so") }
    func registry(_ p: Places) -> Data { files.contents(atPath: p.windowsFolder + "/user.reg") ?? Data() }
    func names(_ folder: String) -> [String] { ((try? files.contentsOfDirectory(atPath: folder)) ?? []).sorted() }
    func isBoosted(_ p: Places) -> Bool {
        front(p) == ours && kept(p) == SelfTest.original && names(p.layer) == ["winemetal.so", "winemetal_real.so"]
    }
    func isOriginal(_ p: Places) -> Bool { front(p) == SelfTest.original && names(p.layer) == ["winemetal.so"] }
    var corrected: Data {
        Data(
            SelfTest.registry.replacingOccurrences(
                of: #""UnitySelectMonitor_h17969598"=dword:00000001"#,
                with: #""UnitySelectMonitor_h17969598"=dword:00000000"#
            ).utf8)
    }

    /// A copy of this program in Petit Mac's Wine folder that just waits. `path` is below wswine.bundle.
    func pretend(_ p: Places, _ path: String, named: String, _ more: String...) throws -> pid_t {
        let file = p.runtime + "/wswine.bundle/" + path
        if !files.fileExists(atPath: file) { try files.copyItem(atPath: package.program, toPath: file) }
        let pid = try startDetached([file, "--stand-in"] + more, name: named)
        started.append(pid)
        _ = wait(3) { Playing.path(pid) == file }
        return pid
    }
    // Not "Z:\…", so that nobody else on this Mac takes it for the real game.
    func pretendGame(_ p: Places) throws -> pid_t {
        try pretend(p, "lib/wine/x86_64-unix/wine", named: #"C:\Test\PetitPlanet.exe"#)
    }
    func pretendServer(_ p: Places) throws -> pid_t { try pretend(p, "bin/wineserver", named: "wineserver") }
    func end(_ pid: pid_t) {
        kill(pid, SIGKILL)
        waitpid(pid, nil, 0)
        started.removeAll { $0 == pid }
    }

    func install(_ p: Places) throws { try Setup(p).install(from: package) }

    // MARK: tests

    func freshInstall() throws {
        let p = try home("fresh")
        var said: [String] = []
        var setup = Setup(p)
        setup.tell = { said.append($0) }
        check(Report(p).words.title == "Not set up yet", "the panel says it is not set up")
        try setup.install(from: package)
        said.forEach { print("       \($0)") }
        check(isBoosted(p), "our library is in place, the original next to it")
        check(
            files.contents(atPath: p.spare + "/winemetal.so") == SelfTest.original,
            "a second copy of the original is kept")
        check(registry(p) == corrected, "only the saved display of the game was changed")
        check(
            files.contents(atPath: p.support + "/user.reg before the last correction") == Data(SelfTest.registry.utf8),
            "the registry file from before is kept")
        let app = p.home + "/Applications/Petit Boost.app"
        let command = NSDictionary(contentsOfFile: p.loginItem)?["ProgramArguments"] as? [String] ?? []
        check(
            Folder(p.loginItems)?.info("com.user.petitboost.plist").map { $0.mode & 0o777 } == 0o644,
            "the login item can only be changed by its owner")
        check(
            command.first?.hasPrefix(app + "/") == true && command.contains("--agent")
                && files.isExecutableFile(atPath: command.first ?? ""),
            "the login item starts the copy in the Applications folder")
        check(Background(p).running() != nil, "the background part runs")
        let r = Report(p)
        check(r.isGood && r.words.title == "Ready", "the panel says: \(r.words.title). \(r.words.detail)")
    }

    func installAgain() throws {
        let p = try home("again")
        try install(p)
        func stamps() -> [FileInfo?] {
            [
                Folder(p.layer)!.info("winemetal.so"), Folder(p.layer)!.info("winemetal_real.so"),
                Folder(p.windowsFolder)!.info("user.reg"),
            ]
        }
        let before = stamps()
        var said: [String] = []
        var setup = Setup(p)
        setup.tell = { said.append($0) }
        try setup.install(from: package)
        check(stamps() == before, "no file was written again")
        check(said.contains("Fixes: in place."), "it says so")
        check(Background(p).running() != nil && programs(p.home).count == 1, "exactly one background part runs")
    }

    /// Another build of the app, made from this one by changing its number.
    func otherVersion(_ folder: String) throws -> Package {
        let app = Package(path: folder + "/Petit Boost.app")
        try makeFolder(folder)
        try files.copyItem(atPath: package.path, toPath: app.path)
        for part in ["/Contents/Library/LoginItems/Petit Boost.app", ""] {
            tool(
                "/usr/bin/plutil",
                ["-replace", "CFBundleVersion", "-string", "20990101.1", app.path + part + "/Contents/Info.plist"])
            tool("/usr/bin/codesign", ["--force", "--sign", "-", app.path + part])
        }
        return app
    }

    func newVersion() throws {
        let p = try home("version")
        try install(p)
        let next = try otherVersion(p.home + "/Downloads")
        let old = Background(p).running()?.pid
        check(next.build == "20990101.1", "there is a newer build")
        try Setup(p).install(from: next)
        check(
            Background(p).running()?.build == next.build
                && Package(path: p.home + "/Applications/Petit Boost.app").build == next.build,
            "app and background part are the new ones")
        check(
            old != Background(p).running()?.pid && programs(p.home).count == 1 && isBoosted(p),
            "the old background part has ended")
        try files.removeItem(atPath: next.path + "/Contents/Library/LoginItems")  // a damaged download
        var said = ""
        do { try Setup(p).install(from: next) } catch { said = "\(error)" }
        check(
            said.contains("damaged") && Background(p).running()?.build == next.build
                && names(p.home + "/Applications") == ["Petit Boost.app", "PetitMac.app"],
            "a damaged app is refused and the installed one goes on: \(said)")
        try Background(p).stop()
        check(Background(p).running() == nil, "the background part can be stopped")
        // When a version whose inner app has another name can't be replaced, it has to go on as it was.
        let inner = p.home + "/Applications/Petit Boost.app/Contents/Library/LoginItems/"
        try files.moveItem(atPath: inner + "Petit Boost.app", toPath: inner + "Petit Boost Agent.app")
        let item = try String(contentsOfFile: p.loginItem, encoding: .utf8).replacingOccurrences(
            of: "LoginItems/Petit Boost.app", with: "LoginItems/Petit Boost Agent.app")
        try item.write(toFile: p.loginItem, atomically: true, encoding: .utf8)
        try Direct(places: p).start(Known.label, item: p.loginItem)
        check(wait(5) { Background(p).running() != nil }, "a version from before with another name inside runs")
        _ = try? Setup(p).install(from: next)
        check(
            Background(p).running() != nil && (try? String(contentsOfFile: p.loginItem, encoding: .utf8)) == item,
            "it goes on as it was when the update fails")
    }

    func olderLibrary() throws {
        let p = try home("older")
        try older.write(to: URL(fileURLWithPath: p.layer + "/winemetal.so"))  // as install.sh left it
        try SelfTest.original.write(to: URL(fileURLWithPath: p.layer + "/winemetal_real.so"))
        try Data().write(to: URL(fileURLWithPath: p.layer + "/petit_boost.timeonly"))
        check(Layer(p).state() == .outdated, "it is recognised as ours")
        check(try Layer(p).install() == .updated && isBoosted(p), "it is replaced, the old switch file is gone")
    }

    func petitMacUpdate() throws {
        let p = try home("update")
        try install(p)
        // let the background part finish its first look, so that only the event can wake it
        Thread.sleep(forTimeInterval: 2)
        try petitMacReplaces(p, with: SelfTest.original)
        check(isOriginal(p), "Petit Mac has put its own file back")
        let start = Date()
        check(
            wait(10) { self.isBoosted(p) },
            String(format: "the background part put ours back by itself after %.1f s", Date().timeIntervalSince(start)))
        try files.removeItem(atPath: p.runtime)  // "Reset All" in Petit Mac …
        check(
            wait(3) { Report(p).words.title == "Petit Mac isn't ready yet" },
            "after a reset the panel says that Petit Mac isn't ready")
        Thread.sleep(forTimeInterval: 2)
        try layerFolder(p, at: p.runtime + "/dxmt", SelfTest.original)  // … and its setup
        check(wait(10) { self.isBoosted(p) }, "after a new setup ours is back as well")
    }

    func petitMacLater() throws {
        let p = try home("later")
        try files.removeItem(atPath: p.petitMac)
        try install(p)
        check(
            Report(p).words.title == "Petit Mac isn't ready yet" && names(p.petitMac).isEmpty,
            "Petit Boost can be there first and waits")
        Thread.sleep(forTimeInterval: 2)
        try makeFolder(p.windowsFolder)
        try Data(SelfTest.registry.utf8).write(to: URL(fileURLWithPath: p.windowsFolder + "/user.reg"))
        try layerFolder(p, at: p.runtime + "/dxmt", SelfTest.original)
        check(
            wait(10) { self.isBoosted(p) && self.registry(p) == self.corrected },
            "when Petit Mac's folder appears, the fixes follow by themselves")
        let log = (try? String(contentsOfFile: p.log, encoding: .utf8)) ?? ""
        check(!log.contains("still working"), "setup and background part do not get in each other's way")
    }

    func unknownVersion() throws {
        let p = try home("unknown")
        try install(p)
        try petitMacReplaces(p, with: unknown)
        Thread.sleep(forTimeInterval: 3)
        check(front(p) == unknown && names(p.layer) == ["winemetal.so"], "nothing was touched")
        check(try Layer(p).install() == .unknown, "installing by hand refuses as well")
        check(Report(p).words.title == "Petit Mac has changed", "the panel says: \(Report(p).words.detail)")
        // Files of a kind we have never seen are no reason to repair anything, even though a second copy of the
        // original is there.
        for (name, start) in [
            ("a universal library", [0xca, 0xfe, 0xba, 0xbe, 0, 0, 0, 2] as [UInt8]),
            ("some other file", Array("#!/bin/sh\n".utf8)),
        ] {
            let strange = Data(start) + SelfTest.original.prefix(50_000)
            try petitMacReplaces(p, with: strange)
            check(
                try Layer(p).install() == .unknown && front(p) == strange && names(p.layer) == ["winemetal.so"],
                "\(name) is left alone")
        }
        // Half a file that Petit Mac itself left there, in a version we have no copy of: also not ours.
        try petitMacReplaces(p, with: unknown.prefix(9000))
        try "v-next".write(toFile: p.layerVersion, atomically: true, encoding: .utf8)
        check(
            try Layer(p).install() == .unknown && Layer(p).remove() == .unknown && front(p) == unknown.prefix(9000),
            "a damaged file of a newer Petit Mac is left alone")
        try petitMacReplaces(p, with: unknown)
        // The same, but with our kept original still lying next to it.
        try SelfTest.original.write(to: URL(fileURLWithPath: p.layer + "/winemetal_real.so"))
        check(
            try Layer(p).install() == .unknown && front(p) == unknown,
            "a new version is not mistaken for ours when our kept file is next to it")
        try Setup(p).remove()
        check(front(p) == unknown && names(p.layer) == ["winemetal.so"], "removing leaves it alone too")
    }

    func damagedFiles() throws {
        let p = try home("damaged")
        try Layer(p).install()
        func put(_ d: Data?, _ name: String) throws {
            if let d {
                try d.write(to: URL(fileURLWithPath: p.layer + "/" + name))
            } else {
                try? files.removeItem(atPath: p.layer + "/" + name)
            }
        }
        try put(ours.prefix(9000), "winemetal.so")
        check(Layer(p).state() == .repairable, "half a library is noticed")
        check(try Layer(p).install() == .repaired && isBoosted(p), "and repaired")
        try put(Data(), "winemetal.so")
        check(try Layer(p).install() == .repaired && isBoosted(p), "an empty file is repaired")
        try put(Data(count: 20_000), "winemetal.so")
        check(
            try Layer(p).install() == .repaired && isBoosted(p),
            "a file full of zeros, as after a power cut, is repaired")
        try put(nil, "winemetal.so")
        check(try Layer(p).install() == .repaired && isBoosted(p), "a missing library is repaired")
        try put(nil, "winemetal_real.so")
        check(try Layer(p).install() == .repaired && isBoosted(p), "a missing original comes back from the second copy")
        var bad = SelfTest.original
        bad[77] ^= 1
        try put(bad, "winemetal_real.so")
        check(try Layer(p).install() == .repaired && isBoosted(p), "so does a damaged one")
        try put(nil, "winemetal_real.so")
        check(try Layer(p).remove() == .restored && isOriginal(p), "removing works from the second copy as well")
        func lose() throws {
            try Layer(p).install()
            try put(nil, "winemetal_real.so")
            try files.removeItem(atPath: p.spare)
        }
        try lose()
        // so that it counts as set up
        try makeFolder(p.loginItems)
        try Data().write(to: URL(fileURLWithPath: p.loginItem))
        check(
            Layer(p).state() == .broken && Report(p).words.title == "Petit Mac needs a repair",
            "without any copy the panel says: \(Report(p).words.detail)")
        check(
            try Layer(p).install() == .lost && names(p.layer).isEmpty,
            "the useless rest is taken out, so that Petit Mac installs its files again")
        check(Report(p).words.title == "Petit Mac isn't ready yet", "then the panel says: \(Report(p).words.detail)")
        try put(SelfTest.original, "winemetal.so")
        try lose()
        check(try Layer(p).remove() == .lost && names(p.layer).isEmpty, "removing Petit Boost is possible then as well")
        check(
            Setup(p).farewell(inTrash: true).hasPrefix("Petit Mac's own graphics file is missing."),
            "then the panel says: \(Setup(p).farewell(inTrash: true))")
        // A newer Petit Boost may have put the original of a newer version there. This one must not lose it.
        func newer(_ d: Data?) throws {
            try put(d, "winemetal.so")
            try put(unknown, "winemetal_real.so")
        }
        try newer(older)
        check(
            try Layer(p).state() == .unknown && Layer(p).install() == .unknown && front(p) == older
                && kept(p) == unknown, "the pair of a newer Petit Boost is left alone")
        check(
            try Layer(p).remove() == .restored && front(p) == unknown && names(p.layer) == ["winemetal.so"],
            "removing puts back what was there, even if it is a version we don't know")
        try newer(ours.prefix(9000))
        check(
            try Layer(p).install() == .unknown && front(p) == unknown && names(p.layer) == ["winemetal.so"],
            "if its library is damaged, that original goes back in place")
    }

    /// Whatever happens, the game must find a working pair of files.
    func isUsable(_ p: Places) -> Bool {
        front(p) == SelfTest.original || ((front(p) == ours || front(p) == older) && kept(p) == SelfTest.original)
    }

    func powerCuts() throws {
        let p = try home("power")
        let starts: [(String, () throws -> Void)] = [
            (
                "fresh",
                {
                    try self.reset(p)
                    try? self.files.removeItem(atPath: p.spare)
                }
            ),
            (
                "older library",
                {
                    try self.reset(p)
                    try self.older.write(to: URL(fileURLWithPath: p.layer + "/winemetal.so"))
                    try SelfTest.original.write(to: URL(fileURLWithPath: p.layer + "/winemetal_real.so"))
                }
            ),
            (
                "original only in the second copy",
                {
                    try self.reset(p)
                    try Layer(p).install()
                    try self.files.removeItem(atPath: p.layer + "/winemetal_real.so")
                }
            ),
        ]
        for (name, prepare) in starts {
            var steps: [String] = []
            try prepare()
            var dry = Layer(p)
            dry.step = { steps.append($0) }
            try dry.install()
            var good = true
            for cut in steps.indices {
                try prepare()
                let usableBefore = isUsable(p)
                var layer = Layer(p)
                var n = 0
                layer.step = { _ in
                    if n == cut { throw PowerCut() }
                    n += 1
                }
                do {
                    try layer.install()
                    good = false
                } catch is PowerCut {}
                if usableBefore { good = good && isUsable(p) }
                try Layer(p).install()
                good = good && isBoosted(p)
                try Layer(p).remove()
                good = good && isOriginal(p)
            }
            check(good, "putting in place, \(name): \(steps.count) places to stop (\(steps.joined(separator: ", ")))")
        }
        try reset(p)
        var display = SavedDisplay(p)
        var stops = 0
        var good = true
        for cut in 0..<2 {
            var n = 0
            display.step = { _ in
                if n == cut {
                    stops += 1
                    throw PowerCut()
                }
                n += 1
            }
            do {
                try display.correct()
                good = false
            } catch is PowerCut {}
            good = good && registry(p) == Data(SelfTest.registry.utf8)
        }
        good =
            try good && SavedDisplay(p).correct() == .corrected(from: 1) && registry(p) == corrected
            && !names(p.windowsFolder).contains { $0.hasPrefix(".petitboost") }
        check(good && stops == 2, "saved display: the file is either the old or the new one, never a part")
    }

    func reset(_ p: Places) throws {
        try? files.removeItem(atPath: p.runtime + "/dxmt")
        try layerFolder(p, at: p.runtime + "/dxmt", SelfTest.original)
        try Data(SelfTest.registry.utf8).write(to: URL(fileURLWithPath: p.windowsFolder + "/user.reg"))
    }

    func killed() throws {
        let p = try home("killed")
        try reset(p)
        let program = package.program
        var good = true
        var cut = 0
        var done = 0
        for i in 0..<60 {
            if i % 2 == 0 { try reset(p) }
            if i % 7 == 0 { try? files.removeItem(atPath: p.spare) }
            let pid = try startDetached([program, i % 4 == 3 ? "--remove" : "--repair", "--home", p.home])
            usleep(UInt32((i * 7919) % 45) * 1000)
            kill(pid, SIGKILL)
            var status: Int32 = 0
            waitpid(pid, &status, 0)
            if status & 0x7f == SIGKILL { cut += 1 } else { done += 1 }
            good = good && isUsable(p) && [Data(SelfTest.registry.utf8), corrected].contains(registry(p))
        }
        check(
            good,
            "60 rounds, \(cut) killed on the way and \(done) finished: always a working pair of files and a whole registry file"
        )
        try Layer(p).install()
        try SavedDisplay(p).correct()
        check(isBoosted(p) && registry(p) == corrected, "the next run completes everything")
    }

    func gameRuns() throws {
        let p = try home("game")
        let pid = try pretendGame(p)
        check(Playing(p).game == pid, "the game is noticed")
        try install(p)
        check(isOriginal(p) && registry(p) == Data(SelfTest.registry.utf8), "nothing is touched while it runs")
        check(Report(p).words.title == "Playing without the fixes", "the panel says: \(Report(p).words.detail)")
        try Data().write(to: URL(fileURLWithPath: p.gameLog))
        check(Report(p).game == .on(fixed: true), "with a log from the library it says that the fixes are active")
        try "Petit Boost 1.0 (x)\npaused after failed starts, doing nothing\n".write(
            toFile: p.gameLog, atomically: true, encoding: .utf8)
        check(Report(p).game == .on(fixed: false), "but not with the log of a library that paused itself")
        try Data().write(to: URL(fileURLWithPath: p.gameLog))
        var strange = Report(p)
        strange.game = .on(fixed: false)
        strange.layer = .unknown
        check(
            !strange.words.detail.contains("next launch"),
            "with an unknown version it does not promise the fixes for the next launch: \(strange.words.detail)")
        try Data(contentsOf: URL(fileURLWithPath: p.layer + "/winemetal.so")).write(
            to: URL(fileURLWithPath: p.layer + "/winemetal_real.so"))
        try older.write(to: URL(fileURLWithPath: p.layer + "/winemetal.so"))
        check(
            Report(p).words.title == "Playing with another version",
            "but not when they are those of another version: \(Report(p).words.detail)")
        var said = ""
        do { try Setup(p).remove() } catch { said = "\(error)" }
        check(said.hasPrefix("Quit Petit Planet first") && Background(p).running() != nil, "removing refuses: \(said)")
        end(pid)
        let start = Date()
        check(
            wait(10) { self.isBoosted(p) && self.registry(p) == self.corrected },
            String(
                format: "%.1f s after the game has ended the background part puts everything in place",
                Date().timeIntervalSince(start)))
        try? files.removeItem(atPath: p.gameLog)
        let next = try pretendGame(p)
        check(
            Report(p).words.title == "Petit Planet is starting",
            "right after the next launch the window waits for the library: \(Report(p).words.detail)")
        try "Petit Boost 1.0 (x)\nwindow: ready\n".write(toFile: p.gameLog, atomically: true, encoding: .utf8)
        check(Report(p).words.title == "Playing with the fixes", "and with its log it says that the fixes are active")
        end(next)
    }

    func wineserverRuns() throws {
        let p = try home("server")
        try install(p)
        let game = try pretendGame(p)
        let server = try pretendServer(p)
        try petitMacReplaces(p, with: SelfTest.original)  // would never happen during play, but makes a repair due
        try Data(SelfTest.registry.utf8).write(to: URL(fileURLWithPath: p.windowsFolder + "/user.reg"))
        Thread.sleep(forTimeInterval: 2.5)
        end(game)
        Thread.sleep(forTimeInterval: 2.5)
        check(Playing(p).game == nil && !Playing(p).isIdle, "the game has ended, Wine's server still runs")
        check(isOriginal(p) && registry(p) == Data(SelfTest.registry.utf8), "nothing is touched")
        check(try Layer(p).install() == .waiting && SavedDisplay(p).correct() == .waiting, "by hand neither")
        check(Report(p).words.title == "Almost ready", "the panel says: \(Report(p).words.detail)")
        end(server)
        check(
            wait(10) { self.isBoosted(p) && self.registry(p) == self.corrected },
            "after its end everything is put in place")
    }

    func lastMoment() throws {
        let p = try home("last")
        var layer = Layer(p)
        var started = false
        layer.playing = { started }
        layer.step = { if $0 == "library written" { started = true } }
        check(
            try layer.install() == .waiting && front(p) == SelfTest.original
                && !names(p.layer).contains { $0.hasPrefix(".petitboost") },
            "graphics file: stops right before the exchange")
        var display = SavedDisplay(p)
        started = false
        display.playing = { started }
        display.step = { if $0 == "new file written" { started = true } }
        check(
            try display.correct() == .waiting && registry(p) == Data(SelfTest.registry.utf8), "registry file: the same")
    }

    func sameMoment() throws {
        let p = try home("same")
        var layer = Layer(p)
        layer.step = {
            if $0 == "library written" {
                try self.files.removeItem(atPath: p.layer + "/winemetal.so")
                try self.unknown.write(to: URL(fileURLWithPath: p.layer + "/winemetal.so"))
            }
        }
        var said = ""
        do { try layer.install() } catch { said = "\(error)" }
        check(front(p) == unknown && said.contains("try again"), "a file Petit Mac wrote in between survives")
        try reset(p)
        layer.step = { if $0 == "original kept" { try self.petitMacReplaces(p, with: self.unknown) } }
        _ = try? layer.install()
        check(
            front(p) == unknown && names(p.layer) == ["winemetal.so"],
            "a folder Petit Mac exchanged in between is not touched")
        try reset(p)
        var display = SavedDisplay(p)
        var theirs = Data()
        display.step = {
            if $0 == "new file written" {
                theirs = Data(
                    SelfTest.registry.replacingOccurrences(of: "\"Zeta\"=\"x\"", with: "\"Zeta\"=\"new\"").utf8)
                try theirs.write(to: URL(fileURLWithPath: p.windowsFolder + "/user.reg"), options: .atomic)
            }
        }
        said = ""
        do { try display.correct() } catch { said = "\(error)" }
        check(registry(p) == theirs && said.contains("try again"), "a setting Petit Mac saved in between survives")
        check(try SavedDisplay(p).correct() == .corrected(from: 1), "the next try works")
        let taken = try Guard.take(p)
        said = ""
        do { _ = try Guard.take(p, patience: 0.2) } catch { said = "\(error)" }
        check(said.contains("still working"), "two parts of Petit Boost never work at the same time")
        taken.release()
        check((try? Guard.take(p, patience: 0.2))?.release() != nil, "and the next one gets its turn at once")
    }

    func savedDisplay() throws {
        let p = try home("display")
        func put(_ text: String) throws -> Data {
            let d = Data(text.utf8)
            try d.write(to: URL(fileURLWithPath: p.windowsFolder + "/user.reg"))
            return d
        }
        chmod(p.windowsFolder + "/user.reg", 0o640)
        check(
            try SavedDisplay(p).correct() == .corrected(from: 1) && registry(p) == corrected,
            "1 becomes 0, the same name under other keys stays")
        check(
            Folder(p.windowsFolder)?.info("user.reg").map { $0.mode & 0o777 } == 0o640,
            "the access rights stay as they were")
        check(try SavedDisplay(p).correct() == .fine, "nothing to do the second time")
        _ = try put(
            SelfTest.registry.replacingOccurrences(
                of: #""UnitySelectMonitor_h17969598"=dword:00000001"#,
                with: #""UnitySelectMonitor_h17969598"=dword:ffffffff"#))
        check(
            Report(p).text.contains("Saved display: a display that does not exist"),
            "the largest number there is does not trouble --status")
        let largest = try SavedDisplay(p).correct()
        check(
            largest == .corrected(from: .max) && registry(p) == corrected,
            "and is corrected as well: \(Setup.words(largest))")
        var d = try put(SelfTest.registry.replacingOccurrences(of: "\n", with: "\r\n"))
        check(
            try SavedDisplay(p).correct() == .corrected(from: 1) && registry(p).count == d.count,
            "a file with Windows line ends works too")
        d = try put(
            SelfTest.registry.replacingOccurrences(of: "\"UnitySelectMonitor_h17969598\"=dword:00000001\n", with: ""))
        check(try SavedDisplay(p).correct() == .absent && registry(p) == d, "without the value nothing is added")
        d = try put(
            SelfTest.registry.replacingOccurrences(
                of: #"[Software\\miHoYo\\PetitPlanet]"#, with: #"[Software\\miHoYo\\Different]"#))
        check(try SavedDisplay(p).correct() == .absent && registry(p) == d, "without the game's key neither")
        for odd in [
            #""UnitySelectMonitor_h17969598"="1""#, #""UnitySelectMonitor_h17969598"=dword:1"#,
            #""UnitySelectMonitor_h17969598"=dword:0000000z"#, #""UnitySelectMonitor_h17969598"=dword:000000011"#,
        ] {
            d = try put(
                SelfTest.registry.replacingOccurrences(of: #""UnitySelectMonitor_h17969598"=dword:00000001"#, with: odd)
            )
            check(
                try SavedDisplay(p).correct() == .absent && registry(p) == d,
                "an unexpected value is left alone: \(odd.split(separator: "=")[1])")
        }
        d = try put("")
        check(try SavedDisplay(p).correct() == .absent, "an empty file is left alone")
        try files.removeItem(atPath: p.windowsFolder + "/user.reg")
        check(
            try SavedDisplay(p).correct() == .absent && !files.fileExists(atPath: p.windowsFolder + "/user.reg"),
            "a missing file is not created")
        try files.removeItem(atPath: p.windowsFolder)
        check(
            try SavedDisplay(p).correct() == .absent && !files.fileExists(atPath: p.windowsFolder),
            "nor a missing folder")
    }

    func readOnly() throws {
        let p = try home("locked")
        chmod(p.layer, 0o555)
        chmod(p.windowsFolder, 0o555)
        var said = ""
        do { try Layer(p).install() } catch { said = "\(error)" }
        check(isOriginal(p) && said.contains("can't"), "nothing is changed, and it says: \(said)")
        said = ""
        do { try SavedDisplay(p).correct() } catch { said = "\(error)" }
        check(
            registry(p) == Data(SelfTest.registry.utf8) && !said.isEmpty,
            "the registry file stays, and it says: \(said)")
        try? install(p)
        check(Report(p).words.title == "Petit Mac's folder is locked", "the panel says: \(Report(p).words.detail)")
        chmod(p.layer, 0o755)
        chmod(p.windowsFolder, 0o755)
        // any change there wakes the background part
        try files.setAttributes([.modificationDate: Date()], ofItemAtPath: p.layer)
        check(wait(15) { self.isBoosted(p) }, "once the folder is open again the fixes follow by themselves")
    }

    func switches() throws {
        let p = try home("switches")
        check(
            Fix.allCases.allSatisfy { p.isOn($0) != $0.startsOff },
            "at first all fixes are on, except those that wait for you to turn them on")
        try p.set(.smooth, on: true)
        check(
            p.isOn(.smooth) && names(p.support) == ["on-smooth"], "smoother motion is on when there is a file on-smooth"
        )
        try p.set(.smooth, on: false)
        check(!p.isOn(.smooth) && names(p.support).isEmpty, "and off again without a trace")
        try p.set(.monitor, on: false)
        try p.set(.timer, on: false)
        check(names(p.support) == ["off-monitor", "off-timer"], "switching off makes a file off-<name>")
        try install(p)
        check(
            registry(p) == Data(SelfTest.registry.utf8),
            "with \"Open on the main display\" off the registry file is left alone")
        try p.set(.monitor, on: true)
        check(
            wait(10) { self.registry(p) == self.corrected },
            "switched on again, the background part corrects it at once")
        try p.set(.timer, on: true)
        try p.set(.timer, on: true)
        check(Fix.allCases.allSatisfy { p.isOn($0) != $0.startsOff }, "all as at first again")
    }

    /// The tests in Tests/ItemNames. Each one gets an empty folder.
    var nameTests: [(String, () throws -> Void)] {
        guard let catalogue = Catalogue(file: package.names) else {
            return [("item names", { self.check(false, "the pictures of the items can be read") })]
        }
        return NameTests.all.map { name, test in
            (
                "item names: \(name)",
                { [self] in
                    try makeFolder(base + "/names")
                    try test(catalogue, base + "/names", check)
                }
            )
        }
    }

    /// The helper comes and goes. In a stand-in home it never opens macOS' chooser, because that would appear on your
    /// display. It gets a file in place of the window.
    func namesHelper() throws {
        let p = try home("names")
        try install(p)
        func helper() -> pid_t? { Background.holder(of: p.namesLock)?.pid }
        func isGone() -> Bool { !programs(p.home).contains { Playing.arguments($0).contains("--names") } }
        // with the trace that our library leaves in the folder, which the background part watches
        func noticed(_ program: pid_t) -> pid_t {
            try? Data().write(to: URL(fileURLWithPath: p.support + "/starting"))
            try? files.removeItem(atPath: p.support + "/starting")
            return program
        }
        func startGame() throws -> pid_t { noticed(try pretendGame(p)) }
        var game = try startGame()
        check(!wait(2) { helper() != nil }, "nobody has turned it on: nothing is started")
        try p.set(.names, on: true)
        check(
            wait(5) { helper() != nil } && wait(3) { Report(p).namesWait }
                && Report(p).text.contains("Item names: on, but you have to choose the game's window"),
            "turned on while you play it comes at once, and the panel says that you have to choose the window")
        try p.chooseWindow()
        check(wait(2) { !self.names(p.support).contains("names-choose") }, "the panel's button for that reaches it")

        let first = helper()
        let inside = Package(path: p.home + "/Applications/" + Package.name).background
        // waits two seconds, because the one before it could be on its way out
        let second = PetitBoost.run(inside, ["--names", "--home", p.home])
        check(second.status == 0 && first != nil && helper() == first, "a second one ends by itself, the first goes on")
        try p.set(.names, on: false)
        check(
            wait(3, until: isGone) && !wait(1.5) { helper() != nil } && !p.namesWait,
            "turned off, it ends, and nobody starts it again")
        try p.set(.names, on: true)
        check(wait(5) { helper() != nil }, "and comes back at once")
        var crashes = 0
        while crashes < 9, wait(4, until: { helper() != nil }), let pid = helper(), pid > 1 {
            kill(pid, SIGKILL)
            crashes += 1
            _ = wait(1, until: isGone)
        }
        check(
            crashes == 4
                && ((try? String(contentsOfFile: p.log, encoding: .utf8)) ?? "").contains(
                    "That was the last try for this game"),
            "after a crash it is started again, but only three times in a game (\(crashes) crashes)")
        check(wait(2) { !p.namesWait }, "after the last one the panel has no button any more that nobody would answer")
        try p.chooseWindow()
        end(game)
        check(
            wait(3) { !p.namesWait && !self.names(p.support).contains("names-choose") },
            "what a crash has left is put away when the game ends")
        game = try startGame()
        check(wait(5) { helper() != nil }, "in the next game it is there again")
        end(game)
        check(wait(3, until: isGone) && !p.namesWait, "it ends with the game")
        func ends() -> [String] {
            ((try? String(contentsOfFile: p.log, encoding: .utf8)) ?? "").components(separatedBy: "item names: ended, ")
                .dropFirst().map { String($0) }
        }
        check(
            wait(2) { ends().count == 6 } && ends().filter { $0.hasPrefix("exit code 0\n") }.count == 2,
            "except for the four crashes it could save the amounts first")

        // Petit Mac starts the game with steam.exe, which has the game's path behind its own name. It is there two
        // seconds earlier and stays until the game has ended.
        let starter = noticed(
            try pretend(
                p, "lib/wine/x86_64-unix/wine", named: #"C:\windows\system32\steam.exe"#, #"C:\Test\PetitPlanet.exe"#))
        check(!wait(2) { helper() != nil }, "the program that starts the game has no window to look at: nothing yet")
        game = try startGame()
        check(wait(5) { helper() != nil }, "it comes with the game itself")
        end(starter)
        check(!wait(1.5, until: isGone), "and looks at that, not at the one before it")
        end(game)
        check(wait(3, until: isGone), "so it ends with it")

        game = try startGame()
        check(wait(5) { helper() != nil }, "once more, for the background part")
        if let agent = Background(p).running()?.pid, agent > 1 { kill(agent, SIGKILL) }
        check(wait(3, until: isGone), "when that crashes it ends, too")  // here nobody starts that again
        try Background(p).start()
        check(wait(5) { helper() != nil }, "and it comes back with it")
        try Data().write(to: URL(fileURLWithPath: p.newNames))
        let next = try otherVersion(p.home + "/Downloads")
        try Setup(p).install(from: next)
        check(
            wait(5) { Background.holder(of: p.namesLock)?.build == next.build }
                && !files.fileExists(atPath: p.newNames),
            "after an update of the app it is that of the new version, with its own pictures")

        // macOS' permission, which a file stands for here: nothing is asked.
        let choosing = helper()
        check(!p.maySee && !Report(p).maySee && p.namesWait, "without the permission you have to choose the window")
        Model(p).wishToSee()
        check(
            wait(5) { p.askedToSee && Report(p).askedToSee } && !self.names(p.support).contains("names-wish-to-see"),
            "a click in the panel: the background part asks macOS")
        try Data().write(to: URL(fileURLWithPath: p.home + "/may-see"))
        check(
            wait(8) { p.maySee && !p.askedToSee && Report(p).maySee }, "it notices by itself that you have allowed it")
        check(
            wait(6) { helper() != nil && helper() != choosing && !p.namesWait },
            "and another helper comes, which needs no choice")
        try files.removeItem(atPath: p.home + "/may-see")
        Model(p).wishToSee()
        check(wait(8) { !p.maySee && p.askedToSee && p.namesWait }, "taken back, you have to choose again")
        let ownPlaces = try home("names-own")
        let own = Agent(ownPlaces, package)
        let panel = Model(ownPlaces)
        try makeFolder(ownPlaces.support)
        panel.owner = own
        panel.wishToSee()
        check(
            wait(5) { ownPlaces.askedToSee } && !self.names(ownPlaces.support).contains("names-wish-to-see"),
            "a click in the background part's own panel, which its watcher doesn't tell of, asks macOS as well")
        withExtendedLifetime(own) {}

        // Newer pictures of the items without a new app.
        try files.copyItem(atPath: package.names, toPath: p.newNames)
        check(Catalogue(file: p.newNames) != nil, "newer pictures can lie in our folder")
        try Data("PBNAMES1 damaged".utf8).write(to: URL(fileURLWithPath: p.newNames))
        let old = helper()
        if let old, old > 1 { kill(old, SIGTERM) }
        check(wait(6) { helper() != nil && helper() != old }, "when they are damaged, those in the app are used")

        let amounts = Data(#"{"version":1,"items":{"a":1,"b":2,"c":30}}"#.utf8)
        let model = Model(p)
        try amounts.write(to: URL(fileURLWithPath: p.amounts))
        model.set(onlyPointed: true)
        check(
            model.report.amounts == 3 && model.report.onlyPointed && p.onlyPointed,
            "the panel knows how many amounts are remembered, and which names you want")
        model.forgetAmounts()
        model.forgetAmounts()
        check(
            model.report.amounts == 0 && model.problem == nil && !files.fileExists(atPath: p.amounts), "Forget amounts")
        try amounts.write(to: URL(fileURLWithPath: p.amounts))
        // Apple's text recognition keeps something there
        let cache = p.home + "/Library/Caches/\(Known.label).agent"
        try makeFolder(cache + "/com.apple.e5rt.e5bundlecache")
        end(game)
        try Setup(p).remove()
        check(
            isGone() && [p.support, cache].allSatisfy { !files.fileExists(atPath: $0) },
            "removed: no program and no file is left")

        // With everything that belongs to the display, only that nothing appears.
        let other = try home("names-unseen")
        try makeFolder(other.support)
        try other.set(.names, on: true)
        try other.set(onlyPointed: true)
        try Data().write(to: URL(fileURLWithPath: other.home + "/game-is-in-front"))
        let play = try pretendGame(other)
        func says() -> String {
            let said = PetitBoost.run(
                package.background, ["--names", "--unseen", "2", "--home", other.home], limit: 30
            ).output
            print("       \(said.split(separator: "\n").joined(separator: "\n       "))")
            return said
        }
        check(
            says().contains(
                "in front true, chosen false, asked 0, reads false, only pointed true, keys 1\npicture 0 x 0, list - with 0 names"
            ), "without a window it waits for you")
        try Data(count: 1280 * 720 * 4).write(to: URL(fileURLWithPath: other.home + "/game-window"))
        check(
            says().contains(
                "in front true, chosen true, asked 0, reads true, only pointed true, keys 2\npicture 5120 x 2880, list - with 0 names, place (0.0, 0.0, 2560.0, 1440.0) above 26"
            ), "with one it looks for a list")
        end(play)
    }

    func removal() throws {
        let p = try home("removal")
        func everything() -> [String: String] {  // all files except our own places
            var out: [String: String] = [:]
            for case let f as String in files.enumerator(atPath: p.home) ?? .init()
            where !f.hasPrefix("Applications/Petit Boost.app") {
                var folder: ObjCBool = false
                files.fileExists(atPath: p.home + "/" + f, isDirectory: &folder)
                if !folder.boolValue { out[f] = files.contents(atPath: p.home + "/" + f).map(hex) }
            }
            return out
        }
        try corrected.write(to: URL(fileURLWithPath: p.windowsFolder + "/user.reg"))
        let before = everything()
        try install(p)
        for n in ["PetitBoost.txt"] { try Data("log".utf8).write(to: URL(fileURLWithPath: p.logs + "/" + n)) }
        // from an interrupted update
        try files.copyItem(atPath: package.path, toPath: p.home + "/Applications/.Petit Boost new.app")
        try p.set(.window, on: false)
        check(isBoosted(p) && Background(p).running() != nil, "everything is in place")
        let server = try pretendServer(p)
        let start = Date()  // as right after the game has closed
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
            kill(server, SIGKILL)
            waitpid(server, nil, 0)
        }
        try Setup(p).remove()
        check(Date().timeIntervalSince(start) >= 1.4, "it waits for Wine's server to end")
        started = []
        try files.removeItem(atPath: p.runtime + "/wswine.bundle/bin/wineserver")
        let after = everything()
        check(
            after == before,
            "afterwards every file is as it was before (\(before.count) files compared)\(after == before ? "" : ": \(Set(after.keys).symmetricDifference(before.keys))")"
        )
        check(
            !files.fileExists(atPath: p.support) && !files.fileExists(atPath: p.loginItem) && names(p.logs).isEmpty,
            "login item, settings and logs are gone")
        check(programs(p.home).isEmpty, "nothing of ours runs any more")
        try Setup(p).remove()
        check(everything() == before, "removing twice does no harm")
        check(
            Setup(p).farewell(inTrash: true) == "Petit Mac has its original file back. The app is in the Trash.",
            "the panel says: \(Setup(p).farewell(inTrash: true))")
    }

    /// Notes the order of events. `silent` acts as if macOS did not start the background part.
    final class Recorder: Starter {
        let places: Places, silent: Bool
        var events: [String] = []
        init(_ places: Places, silent: Bool = false) {
            self.places = places
            self.silent = silent
        }
        private var direct: Direct { Direct(places: places) }
        func isLoaded(_ label: String) -> Bool { direct.isLoaded(label) }
        func start(_ label: String, item: String) throws {
            events.append("start \(label)")
            if !silent { try direct.start(label, item: item) }
        }
        func stop(_ label: String) throws {
            events.append("stop \(label), ours runs: \(Background(places, starter: direct).running() != nil)")
            try direct.stop(label)
        }
    }

    func launchd() throws {
        let other = "com.user.other"
        let p = try home("launchd")
        let tool = p.home + "/launchctl"
        let log = p.home + "/asked"
        let loaded = p.home + "/loaded-"
        // A stand-in for launchctl that notes what it is asked and remembers what is loaded. Its first start fails, as
        // it can right after a stop.
        try """
        #!/bin/sh
        echo "$@" >> "\(log)"
        case "$1" in
          print) [ -f "\(loaded)${2##*/}" ] ;;
          bootout) rm -f "\(loaded)${2##*/}" ;;
          bootstrap) if [ -f "\(p.home)/once" ]; then touch "\(loaded)$(basename "$3" .plist)"; else touch "\(p.home)/once"; echo "Bootstrap failed: 5: Input/output error"; exit 5; fi ;;
        esac
        """.write(toFile: tool, atomically: true, encoding: .utf8)
        chmod(tool, 0o755)
        try Data().write(to: URL(fileURLWithPath: loaded + other))
        let domain = "gui/\(getuid())"
        let starter = Launchd(tool: tool)
        try starter.start(Known.label, item: p.loginItem)
        try starter.start(Known.label, item: p.loginItem)
        try starter.stop(other)
        let asked = try String(contentsOfFile: log, encoding: .utf8).split(separator: "\n").map(String.init)
        asked.forEach { print("       launchctl \($0.replacingOccurrences(of: p.home, with: "~"))") }
        check(
            asked == [
                "print \(domain)/\(Known.label)", "bootstrap \(domain) \(p.loginItem)",
                "bootstrap \(domain) \(p.loginItem)",
                "print \(domain)/\(Known.label)", "print \(domain)/\(Known.label)", "bootout \(domain)/\(Known.label)",
                "print \(domain)/\(Known.label)", "bootstrap \(domain) \(p.loginItem)",
                "print \(domain)/\(other)", "bootout \(domain)/\(other)", "print \(domain)/\(other)",
            ], "start with a second try, restart, and stopping another one")
        let item =
            try PropertyListSerialization.propertyList(from: Background(p).loginItem(for: package), format: nil)
            as? [String: Any] ?? [:]
        check(
            item["Label"] as? String == "com.user.petitboost" && item["RunAtLoad"] as? Bool == true
                && (item["KeepAlive"] as? [String: Bool])?["SuccessfulExit"] == false,
            "the login item starts at login and again after a crash")
        check(
            Background(Places()).starter is Launchd && Background(p).starter is Direct,
            "launchd is used for the real home only")
    }

    func thrownAway() throws {
        let p = try home("trash")
        try corrected.write(to: URL(fileURLWithPath: p.windowsFolder + "/user.reg"))
        try install(p)
        let app = Package(path: p.home + "/Applications/" + Package.name)
        let game = try pretendGame(p)
        check(
            Setup(p).trash(app) && files.fileExists(atPath: p.home + "/.Trash/Petit Boost.app"),
            "the app goes into the Trash while the game runs")
        Thread.sleep(forTimeInterval: 4.5)
        check(isBoosted(p) && files.fileExists(atPath: p.loginItem), "nothing happens during play")
        end(game)
        check(
            wait(10) {
                self.isOriginal(p) && !self.files.fileExists(atPath: p.support)
                    && !self.files.fileExists(atPath: p.loginItem)
            }, "after the game the background part removes everything it set up")
        check(wait(5) { !Direct(places: p).isLoaded(Known.label) }, "and ends")
        // Petit Mac's folder can't be changed for a while. Nothing may be called removed then, and somebody has to try
        // again.
        try install(p)
        let layer = p.runtime + "/dxmt/wine/x86_64-unix"
        chmod(layer, 0o555)
        defer { chmod(layer, 0o755) }
        try files.removeItem(atPath: p.home + "/.Trash/" + Package.name)
        Thread.sleep(forTimeInterval: 1)
        _ = Setup(p).trash(app)
        check(
            wait(8) { ((try? String(contentsOfFile: p.log, encoding: .utf8)) ?? "").contains("can't change files") }
                && !wait(2) { Background(p).running() == nil }
                && isBoosted(p) && files.fileExists(atPath: p.loginItem),
            "when Petit Mac's folder can't be changed, the background part stays")
        chmod(layer, 0o755)
        files.createFile(atPath: p.runtime + "/something", contents: nil)
        check(
            wait(8) {
                self.isOriginal(p) && !self.files.fileExists(atPath: p.support)
                    && !self.files.fileExists(atPath: p.loginItem)
            }, "and removes everything as soon as it can")
        // Replaced by hand: the old one leaves, the new one is at its place.
        try install(p)
        let old = Background(p).running()?.pid
        try files.moveItem(atPath: app.path, toPath: p.home + "/old.app")
        try files.copyItem(atPath: package.path, toPath: app.path)
        check(
            wait(8) { Background(p).running() == nil } && old != nil && isBoosted(p),
            "replaced by a new version, the old background part makes room and leaves everything in place")
    }

    func commandLine() throws {
        let p = try home("commands")
        func ask(_ words: String...) -> (code: Int32, out: String) {  // only the normal output
            let file = p.home + "/out.txt"
            let line = ([package.program] + words + ["--home", p.home]).map { "'\($0)'" }.joined(separator: " ")
            let code = PetitBoost.run("/bin/sh", ["-c", "\(line) > '\(file)' 2> /dev/null"]).status
            return (code, (try? String(contentsOfFile: file, encoding: .utf8)) ?? "")
        }
        var r = ask("--status")
        check(
            r.code == 1 && r.out.hasPrefix("Petit Boost: Not set up yet."),
            "--status answers 1 and says why when it is not set up")
        let game = try pretendGame(p)
        check(ask("--repair").code == 3 && isOriginal(p), "--repair answers 3 while the game runs")
        end(game)
        r = ask("--install")
        check(r.code == 0 && isBoosted(p), "--install")
        r = ask("--status")
        check(
            r.code == 0 && r.out.hasPrefix("Petit Boost: Ready.") && r.out.contains("Fixes: in place\nHelper: running"),
            "--status answers 0 when all is well")
        check(ask("--repair").code == 0, "--repair answers 0")
        check(
            ask("--snapshot", p.home + "/panel.png").code == 0
                && NSImage(contentsOfFile: p.home + "/panel.png").map { $0.size.width >= Panel.width } == true,
            "--snapshot draws the panel")
        check(ask("--remove").code == 0 && isOriginal(p), "--remove")
        let inner = PetitBoost.run(package.background, ["--unseen", "0.5", "--home", p.home], limit: 10)
        check(
            inner.output.contains("Not set up yet") && isOriginal(p),
            "the inner app, opened instead of the app itself, puts nothing back")
        check(ask("--nonsense").code == 2 && ask("--snapshot").code == 2, "anything else answers 2")
    }

    /// Does what the panel asks for in this program.
    final class Stand: Owner {
        let places: Places, package: Package
        var done = 0, closed = 0, ended = 0, switches: [Fix] = []
        init(_ places: Places, _ package: Package) {
            self.places = places
            self.package = package
        }
        func putRight() throws { try Setup(places).install(from: package) }
        func wasPutRight() { done += 1 }
        func remove() throws { try Setup(places).remove() }
        func switched(_ fix: Fix) { switches.append(fix) }
        func wished() {}
        func changedLanguage() {}
        func wasRead() {}
        func close() { closed += 1 }
        func end() { ended += 1 }
    }

    func panel() throws {
        let p = try home("panel")
        let stand = Stand(p, package)
        let model = Model(p)
        model.owner = stand
        check(model.report.words.action == .setUp, "it offers to set everything up")
        model.act(.setUp)
        check(model.working, "its buttons rest while it works")
        check(
            wait(15) { !model.working } && stand.done == 1 && model.report.words.title == "Ready" && isBoosted(p),
            "Set Up does it")
        model.set(.timer, on: false)
        check(
            model.report.on[.timer] == false && names(p.support).contains("off-timer") && stand.switches == [.timer],
            "a switch works")
        tool("/bin/mv", [p.runtime + "/dxmt", p.runtime + "/aside"])
        model.look()
        check(model.report.words.title == "Petit Mac isn't ready yet", "it shows that Petit Mac's files are gone")
        tool("/bin/mv", [p.runtime + "/aside", p.runtime + "/dxmt"])
        model.look()
        check(model.report.words.title == "Ready", "and that they are back")
        try "x".write(toFile: p.support + "/paused", atomically: true, encoding: .utf8)
        model.report.paused = true
        model.act(.resume)
        check(
            !files.fileExists(atPath: p.support + "/paused") && model.report.words.title == "Ready",
            "Turn Back On ends the library's pause")
        try Background(p).stop()  // it was started by a button, on a thread that has all signals blocked
        check(Background(p).running() == nil, "a background part started by the panel can be stopped")

        // The real app with its real panel, only fully transparent and without focus.
        let app = p.home + "/Applications/Petit Boost.app"
        let program = app + "/Contents/MacOS/PetitBoost"
        let inside = Package(path: app).background
        func open(_ program: String, _ words: String...) -> String {
            PetitBoost.run(program, words + ["--home", p.home], limit: 30).output
        }
        let other = try home("panel-other")
        var result = PetitBoost.run(package.program, ["--unseen", "2", "--home", other.home]).output
        print("       \(result.split(separator: "\n").prefix(2).joined(separator: "\n       "))")
        check(
            result.contains("shown true, in front false\nPetit Boost: Not set up yet."),
            "a copy that is not set up shows the panel by itself")
        result = open(inside, "--agent", "--unseen", "2")
        print("       \(result.split(separator: "\n").prefix(3).joined(separator: "\n       "))")
        check(
            result.contains("asked for false, page main\npanel 300 x ")
                && result.contains("open true, in front false\nPetit Boost: Ready."),
            "the background part shows the panel")
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { _ = open(program) }  // somebody opens the app
        result = open(inside, "--agent", "--unseen", "5")
        check(
            result.contains("asked for true, page main"), "opening the installed app makes the background part show it")
        try answer("1.1.0").write(to: URL(fileURLWithPath: p.home + "/stand-in-service"))
        try reports(["1.1.0"]).write(to: URL(fileURLWithPath: p.home + "/stand-in-issues"))
        try Data().write(to: URL(fileURLWithPath: p.home + "/petit-mac-is-in-front"))
        result = open(inside, "--agent", "--unseen", "3")
        check(result.contains("asked for true, page news"), "with Petit Mac in front, the news opens by itself")
        for name in ["stand-in-service", "stand-in-issues", "petit-mac-is-in-front"] {
            try files.removeItem(atPath: p.home + "/" + name)
        }

        // Opening the installed app starts the background part when it does not run, and puts right a login item that
        // is not its own.
        try files.copyItem(atPath: p.loginItem, toPath: p.home + "/item")
        try Data("<plist/>".utf8).write(to: URL(fileURLWithPath: p.loginItem))
        result = open(program)
        let first = Background(p).running()?.pid
        check(
            result.contains("handed over") && first != nil
                && files.contents(atPath: p.loginItem) == files.contents(atPath: p.home + "/item"),
            "opening the app starts a missing background part and corrects the login item")
        _ = open(program)
        check(
            first != nil && Background(p).running()?.pid == first,
            "it leaves a background part of the same version running")

        model.remove()
        check(
            wait(15) { !model.working }
                && model.page == .gone("Petit Mac has its original file back. You can now throw this app away.")
                && isOriginal(p) && Background(p).running() == nil, "Remove takes everything out and says so")
        let game = try pretendGame(other)
        let busy = Model(other)
        let second = Stand(other, package)
        busy.owner = second
        busy.remove()
        check(
            wait(20) { !busy.working } && busy.page == .main
                && busy.problem?.hasPrefix("Quit Petit Planet first.") == true,
            "during play it says why it can't: \(busy.problem ?? "nothing")")
        end(game)
    }

    func words() throws {
        for s in Snapshot.states { print("       \(s.name): \(s.report.words.title). \(s.report.words.detail)") }
        check(
            Set(Snapshot.states.map { $0.report.words.title }).count == Snapshot.states.count,
            "every situation has its own words")
        let p = try home("words")
        try Layer(p).install()
        try makeFolder(p.support)
        let build = package.info["PetitBoostLibraryBuild"] as? String ?? "?"
        try build.write(toFile: p.support + "/paused", atomically: true, encoding: .utf8)
        check(Report(p).paused, "the library's own pause is noticed")
        try "another build".write(toFile: p.support + "/paused", atomically: true, encoding: .utf8)
        check(!Report(p).paused, "one left by another build does not count")
        try build.write(toFile: p.support + "/paused", atomically: true, encoding: .utf8)
        Pause.end(p)
        check(!Report(p).paused, "and it can be ended")
    }
}
