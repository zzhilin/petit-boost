import AppKit

/// Updates of the game that break something.
extension SelfTest {
    func programLists() throws {
        try makeFolder(base)
        let file = base + "/a.dll"
        let good = MadeUp.program(
            needs: [("KERNEL32.dll", ["CreateFileW", "#17"]), ("b.dll", ["?Do@Thing@@QEAAXXZ"])],
            later: [("late.dll", ["Sometimes"])], offers: ["One", "Two"], empty: ["Hollow"], version: [2022, 3, 43, 0],
            made: 0x6af4_45c6)
        try good.write(to: URL(fileURLWithPath: file))
        try ProgramFile.reading(file) { p in
            let needs = try p.needs()
            let offers = try p.offers()
            check(
                needs.map { "\($0.file) \($0.functions.joined(separator: " "))\($0.late ? " later" : "")" } == [
                    "kernel32.dll CreateFileW #17", "b.dll ?Do@Thing@@QEAAXXZ", "late.dll Sometimes later",
                ], "what a program asks for is read, also by number and only later")
            check(p.made == 0x6af4_45c6 && p.version() == "2022.3.43.0", "when it was built, and its version")
            check(Set(offers.keys) == ["One", "Two", "Hollow", "#1", "#2", "#3"], "and what it offers")
            check(
                p.isEmpty("Hollow", at: offers["Hollow"]!) && !p.isEmpty("One", at: offers["One"]!)
                    && !p.isEmpty("Other", at: offers["Hollow"]!),
                "functions that Wine knows by name only are told from real ones")
        }
        try MadeUp.program(groups: [("api-ms-win-core-file-l1-1", "KERNEL32.dll"), ("ext-ms-none-l1-1", "")]).write(
            to: URL(fileURLWithPath: file))
        check(
            try ProgramFile.groups(file) == ["api-ms-win-core-file-l1-1": "kernel32.dll", "ext-ms-none-l1-1": ""],
            "names that stand for a group of functions")

        // Damaged files: every number in them can be anything. They are only made in memory.
        check(
            try ProgramFile.reading([UInt8](good)) { try $0.needs().count == 3 && $0.offers().count == 6 },
            "a program in memory is read like a file")
        func survives(_ d: Data) -> Bool {  // whatever comes out, it comes soon
            let start = Date()
            let bytes = [UInt8](d)
            _ = try? ProgramFile.reading(bytes) { p in
                _ = p.version()
                _ = try? p.needs()
                if let all = try? p.offers() { for (name, at) in all { _ = p.isEmpty(name, at: at) } }
            }
            _ = try? ProgramFile.reading(bytes) { try $0.groups() }
            return Date().timeIntervalSince(start) < 1
        }
        check((0..<good.count).allSatisfy { survives(good.prefix($0)) }, "cut off at each of its \(good.count) bytes")
        check(
            (0..<good.count).allSatisfy { i in
                ([0, 1, 0x7f, 0x80, 0xff] as [UInt8]).allSatisfy { v in
                    var d = good
                    d[i] = v
                    return survives(d)
                }
            }, "each byte changed in five ways")
        var random = SystemRandomNumberGenerator()
        check(
            (0..<4000).allSatisfy { _ in
                var d = good
                for _ in 0..<Int.random(in: 1...6, using: &random) {
                    let i = Int.random(in: 0..<(d.count - 4), using: &random)
                    for k in 0..<4 {
                        d[i + k] = [0, 0xff, 0x80, 0x10, UInt8.random(in: 0...255, using: &random)].randomElement()!
                    }
                }
                return survives(d)
            }, "4000 files with several wrong numbers")
        // a list that never ends, of names that never end
        var endless = MadeUp.program(needs: [("a.dll", [])])
        endless.append(Data(repeating: 0x11, count: 9 << 20))
        for i in 0x40..<0x80 { endless[i] = 0x11 }
        check(
            survives(endless) && survives(Data(repeating: 0x5a, count: 100_000)) && survives(Data()),
            "lists without an end, something else, and nothing at all")
        var greedy = [UInt8](
            MadeUp.program(
                needs: [(String(repeating: "a", count: 4000), [])] + Array(repeating: ("b.dll", []), count: 20_000)))
        let list = greedy[0x110..<0x114].reversed().reduce(0) { $0 << 8 | Int($1) } - 0xc00
        let name = Array(greedy[(list + 12)..<(list + 16)])
        // now all of them have the long name
        for i in 1...20_000 { greedy.replaceSubrange((list + 20 * i + 12)..<(list + 20 * i + 16), with: name) }
        check(
            (try? ProgramFile.reading([UInt8](greedy)) { try $0.needs().count }) == nil,
            "a file of \(greedy.count >> 10) KB whose names would take 80 MB")
        for (what, path) in [("a folder", base), ("a missing file", base + "/none"), ("a pipe", base + "/pipe")] {
            if what == "a pipe" { mkfifo(path, 0o644) }
            check((try? ProgramFile.reading(path) { $0.made }) == nil, "\(what) is not a program")
        }

        let lines = Known.programs.map(\.line)
        check(
            lines.count > 40 && lines.compactMap { Program(line: Substring($0)) } == Known.programs
                && Known.programs.allSatisfy(\.isRead),
            "the list of version \(Known.gameVersion) has \(lines.count) files, and each line can be read back")
        check(
            Known.programs.contains { $0.name == Known.game }
                && Judgement(Known.programs, known: Known.programs) == Judgement(),
            "that version has nothing against itself")
    }

    /// Reads the files of a stand-in home and says what they mean.
    func judged(_ p: Places) -> Judgement? {
        guard case .done(let list) = Programs(p).look(), Judgement.isPlausible(list, known: Known.programs) else {
            return nil
        }
        return Judgement(list, known: Known.programs)
    }

    func updatedGame() throws {
        let p = try home("updated")
        let made = try MadeUp(p)
        try playedVersion(p, "1.1.0")
        func also(_ change: () throws -> Void) rethrows -> Judgement? {
            try change()
            defer { try? made.put() }
            return judged(p)
        }
        func say(_ j: Judgement?) -> String { j.map { "\($0.level) \($0.reasons) \($0.remark ?? "")" } ?? "can't tell" }
        check(
            judged(p).map { $0.level == .fine && $0.reasons.isEmpty && $0.remark == nil } == true,
            "an update that asks for nothing new is fine: \(say(judged(p)))")

        var j = try also {
            try made.game("UnityPlayer.dll", needs: [("kernel32.dll", ["CreateFileW"]), ("newthing.dll", ["Start"])])
        }
        check(
            j?.level == .start
                && j?.reasons == [
                    "UnityPlayer.dll needs newthing.dll, which Petit Mac doesn't have, so the game may not start."
                ], "a file that isn't there: \(say(j))")
        j = try also {
            try made.game("GameAssembly.dll", needs: [("kernel32.dll", ["CreateFileW", "BrandNew", "Hollow"])])
        }
        check(
            j?.level == .crash
                && j?.reasons == [
                    "GameAssembly.dll asks Windows for 2 things that Petit Mac doesn't have, so the game may crash."
                ], "functions that aren't there, or by name only: \(say(j))")
        j = try also {
            try made.game("PetitPlanet_Data/Plugins/x86_64/ZFEmbedWeb.dll", needs: [("newthing.dll", ["Start"])])
        }
        check(
            j?.level == .start && j?.reasons.first?.contains("a part of it may not start") == true,
            "a missing file for a plugin that always loaded: \(say(j))")
        j = try also {
            try made.game(
                "PetitPlanet_Data/Plugins/x86_64/HoYoChannel.dll", needs: [("steam_api64.dll", ["SteamAPI_Init"])])
        }
        check(
            j?.level == .start && j?.reasons.first?.contains("HoYoChannel.dll needs steam_api64.dll") == true,
            "a missing file that was looked for only later until now: \(say(j))")
        j = try also { try made.game("NewStarter.dll", needs: [("newthing.dll", ["Start"])]) }
        check(j?.level == .start, "a new file next to the game: \(say(j))")
        j = try also {
            try made.game("UnityPlayer.dll", needs: [("newthing.dll", ["Start"])])
            try made.game("GameAssembly.dll", needs: [("kernel32.dll", ["BrandNew"])])
        }
        check(j?.level == .start && j?.reasons.count == 2, "both at once: \(say(j))")

        // And what must stay silent.
        for (what, change) in [
            (
                "the drivers of the protection ask for more",
                {
                    try made.game(
                        "HoYoKProtect.sys",
                        needs: [("ntoskrnl.exe", ["Secret1", "Secret2"]), ("wdfldr.sys", ["X"]), ("other.sys", ["Y"])])
                }
            ),
            (
                "the protection brings a new driver",
                { try made.game("NewProtect.sys", needs: [("ntoskrnl.exe", ["Secret1"]), ("other.sys", ["Y"])]) }
            ),
            (
                "a crash reporter does",
                { try made.game("UnityCrashHandler64.exe", needs: [("newthing.dll", ["Start"])]) }
            ),
            (
                "something is looked for only when it is used",
                {
                    try made.game(
                        "UnityPlayer.dll", needs: [("kernel32.dll", ["CreateFileW"])],
                        later: [("newthing.dll", ["Start"])])
                }
            ),
            (
                "what was missing before is looked for only later now",
                {
                    try made.game(
                        "PetitPlanet_Data/Plugins/x86_64/HoYoChannel.dll",
                        later: [("steam_api64.dll", ["SteamAPI_Init"])])
                }
            ),
            (
                "a new plugin asks for a shop",
                { try made.game("PetitPlanet_Data/Plugins/x86_64/newshop.dll", needs: [("shop.dll", ["Buy"])]) }
            ),
            (
                "a plugin that never loaded asks for more",
                {
                    try made.game(
                        "PetitPlanet_Data/Plugins/x86_64/libHttpClient.GDK.dll",
                        needs: [("xcurl.dll", ["a"]), ("newthing.dll", ["b"])])
                }
            ),
            (
                "a plugin with gaps gets another one",
                { try made.game("PetitPlanet_Data/Plugins/x86_64/zf_cef.dll", needs: [("kernel32.dll", ["Hollow"])]) }
            ),
            (
                "a name for a group of functions",
                {
                    try made.game(
                        "UnityPlayer.dll",
                        needs: [
                            ("api-ms-win-core-file-l1-2-0.dll", ["CreateFileW"]),
                            ("api-ms-win-crt-heap-l1-1-0.dll", ["malloc"]),
                        ])
                }
            ),
            (
                "the file is in another folder of the game",
                {
                    try made.game("UnityPlayer.dll", needs: [("sidekick.dll", ["Help"])])
                    try made.game("PetitPlanet_Data/Other/Sidekick.dll", offers: ["Help"])
                }
            ),
            (
                "the game brings the file along",
                { try made.game("UnityPlayer.dll", needs: [("baselib.dll", ["Baselib"])]) }
            ),
            (
                "a file was renamed by Petit Mac for the time of play",
                {
                    rename(
                        made.folder + "/PetitPlanet_Data/Plugins/x86_64/vulkan-1.dll",
                        made.folder + "/PetitPlanet_Data/Plugins/x86_64/vulkan-1.dll.petitmac-hidden")
                }
            ),
            (
                "a program file can't be read",
                {
                    try Data("packed in a new way".utf8).write(
                        to: URL(fileURLWithPath: made.folder + "/GameAssembly.dll"))
                }
            ),
            (
                "a file of Wine can't be read",
                {
                    try made.game("UnityPlayer.dll", needs: [("user32.dll", ["Anything"])])
                    try Data("?".utf8).write(to: URL(fileURLWithPath: made.windows + "/user32.dll"))
                }
            ),
        ] as [(String, () throws -> Void)] {
            j = try also(change)
            check(
                j?.level == .fine && j?.reasons.isEmpty == true,
                "silent when \(what)\(j?.remark.map { ": " + $0 } ?? "")")
            try? files.removeItem(atPath: made.folder)
            try? files.removeItem(atPath: made.windows)
            try made.put()
        }
        j = try also {
            try made.game("HoYoKProtect.sys", needs: [("ntoskrnl.exe", ["Secret1"])])
            try made.game("Fresh.dll", needs: [])
            unlink(made.folder + "/baselib.dll")
        }
        check(
            j?.notes.contains("HoYoKProtect.sys now asks for: ntoskrnl.exe!Secret1") == true
                && j?.notes.contains { $0.hasPrefix("new: Fresh.dll") } == true
                && j?.notes.contains("gone: baselib.dll") == true
                && j?.notes.contains { $0.hasPrefix("changed: UnityPlayer.dll, version ") } == true,
            "but the report names all that is different")

        // When nothing can be said.
        func outcome(stop: Bool = false) -> String {
            switch Programs(p, stop: { stop }).look() {
            case .done(let l): Judgement.isPlausible(l, known: Known.programs) ? "done" : "too much is missing"
            case .later: "later"
            case .unable(let why): why
            }
        }
        check(outcome(stop: true) == "later", "while the game runs, it waits")
        try files.moveItem(atPath: made.windows + "/ntdll.dll", toPath: made.windows + "/aside")
        check(outcome().contains("not complete"), "an unfinished Wine: \(outcome())")
        try files.moveItem(atPath: made.windows + "/aside", toPath: made.windows + "/ntdll.dll")
        try made.game("UnityPlayer.dll", needs: (0..<9).map { ("lost\($0).dll", ["x"]) })
        check(
            outcome() == "too much is missing", "many missing files at once mean that Petit Mac is just being changed")
        try made.put()
        try files.moveItem(atPath: made.folder + "/PetitPlanet.exe", toPath: made.folder + "/aside")
        check(outcome().contains("was not found"), "no game in its folder")
        try files.moveItem(atPath: made.folder + "/aside", toPath: made.folder + "/PetitPlanet.exe")
        check(
            [
                "/Volumes/Disk/Games", p.home + "/Documents/Game", p.home + "/Desktop", p.home + "/downloads/x",
                p.home + "/Library/Containers/x/Game",
            ].allSatisfy { Programs.isPrivate($0, home: p.home) } && !Programs.isPrivate(made.folder, home: p.home)
                && !Programs.isPrivate(p.home + "/DocumentsOld", home: p.home),
            "folders where macOS would ask you for permission are not looked at")

        // The whole way: Petit Mac installs an update, and Petit Boost looks at it.
        try makeFolder(p.support)
        try Data().write(to: URL(fileURLWithPath: p.loginItem))
        var notes: [String] = []
        var panels = 0
        var front = false
        let room = Newsroom(p)
        room.ask = { $0(nil) }
        room.again = 1000
        room.askOthers = { v, answer in answer(Others(version: v)) }
        room.notify = { notes.append($0.id) }
        room.popUp = { panels += 1 }
        room.petitMacIsInFront = { front }
        func settle(_ seconds: Double = 5, _ done: () -> Bool = { false }) -> String {
            _ = wait(seconds, until: done)
            defer {
                notes = []
                panels = 0
            }
            return "\(notes.joined(separator: "+")) told, \(panels) shown"
        }
        room.gameChanged()
        check(
            settle { Findings.load(p).files != nil } == " told, 0 shown"
                && Report(p).newsLine == "1.1.0 is installed, nothing speaks against it.",
            "a harmless update: \(Report(p).newsLine)")
        try made.game("UnityPlayer.dll", needs: [("newthing.dll", ["Start"])])
        front = true
        room.gameChanged()
        check(
            settle { panels > 0 } == " told, 1 shown"
                && Report(p).stories.map(\.title) == ["Petit Planet 1.1.0 may not start"],
            "one that may not start is shown while Petit Mac is in front: \(Report(p).stories.first?.text ?? "")")
        front = false
        room.cutShort()
        room.lookNow()
        check(
            settle(0.4) == "against 1.1.0 start told, 0 shown"
                && Report(p).newsLine == "You have 1.1.0. Read the warning above.", "or told by macOS")
        var f = Findings.load(p)
        f.add(Session(seconds: 1200, version: "1.1.0", files: f.files?.key, status: 0, stage: .draws))
        f.save(p)
        check(
            Report(p).stories.isEmpty && Report(p).newsLine == "1.1.0 runs.", "after it ran well, the warning is gone")
        try "Wine 12".write(toFile: p.wine + "/version", atomically: true, encoding: .utf8)
        room.lookNow()
        check(
            settle { Report(p).stories.count == 1 } == " told, 0 shown",
            "with another Wine it counts again, but isn't told twice")
        try made.put()
        room.lookNow()
        check(
            settle { Report(p).stories.isEmpty } == " told, 0 shown" && Report(p).stories.isEmpty,
            "when the files are fine again, so is the panel")
        try made.game("UnityPlayer.dll", needs: [("newthing.dll", ["Start"])])
        let before = Findings.load(p).files
        room.gameChanged()
        // everything else stays the same
        let note = try String(contentsOfFile: p.gameRecord, encoding: .utf8)
        let busy = note.replacingOccurrences(of: #""installed""#, with: #""installing""#)
        check(note != busy, "Petit Mac notes what it is doing")
        try Data(busy.utf8).write(to: URL(fileURLWithPath: p.gameRecord), options: .atomic)
        check(
            settle(0.6) == " told, 0 shown" && Findings.load(p).files == before,
            "while Petit Mac is still changing the files, nothing counts")
        try playedVersion(p, "1.1.0")
        let game = try pretendGame(p)
        room.gameChanged()
        check(settle(0.5) == " told, 0 shown" && Findings.load(p).files == before, "nor during play")
        end(game)
    }

    func otherPlayers() throws {
        for (text, version, isNamed) in [
            ("Petit Planet 1.1.0 crashes", "1.1.0", true), ("v1.1.0", "1.1.0", true),
            ("since the update to 1.1.0.", "1.1.0", true), ("(1.1.0)", "1.1.0", true), ("版本1.1.0闪退", "1.1.0", true),
            ("Game: 1.1.0\n", "1.1.0", true),
            ("After patch 1.1 it hangs", "1.1.0", true), ("Version 1.1", "1.1.0", true),
            ("on my Mac, 1.1.0 is broken", "1.1.0", true), ("macOS 26.7, game 1.1.0", "1.1.0", true),
            ("1.1.0.2", "1.1.0", false), ("11.1.0", "1.1.0", false), ("21.1.01", "1.1.0", false),
            ("macOS 1.1.0", "1.1.0", false), ("Petit Mac v1.1.0", "1.1.0", false),
            ("### Petit Mac Version or Commit\n\n1.1.0", "1.1.0", false),
            ("DXMT 1.1.0", "1.1.0", false), ("1.1 GB", "1.1.0", false), ("1.10", "1.1.0", false),
            ("1.2.0", "1.1.0", false), ("", "1.1.0", false), ("game 1.1.0", "x", false), ("game 7", "7", false),
        ] {
            check(
                Others.names(version, in: text) == isNamed,
                "\"\(text.replacingOccurrences(of: "\n", with: " "))\" \(isNamed ? "names" : "does not name") \(version)"
            )
        }

        var next = 0
        func issue(
            _ title: String, _ body: String? = nil, by: Int? = nil, labels: [String] = [], likes: Int = 0,
            more: String = ""
        ) -> String {
            next += 1
            let text = { (s: String?) in
                s.map {
                    String(
                        decoding: try! JSONSerialization.data(withJSONObject: [$0]).dropFirst().dropLast(),
                        as: UTF8.self)
                } ?? "null"
            }
            return
                "{\"number\":\(next),\"state\":\"open\",\"title\":\(text(title)),\"body\":\(text(body)),\"user\":{\"id\":\(by ?? next)},\"labels\":[\(labels.map { "{\"name\":\"\($0)\"}" }.joined(separator: ","))],\"reactions\":{\"+1\":\(likes)}\(more)}"
        }
        func read(_ issues: [String], _ releases: String = "[]") -> Others? {
            Others.read(
                issues: Data("[\(issues.joined(separator: ","))]".utf8), releases: Data(releases.utf8), about: "1.1.0",
                petitMac: "0.2.5")
        }
        func is_(_ trouble: Bool, _ what: String, _ issues: [String]) {
            let o = read(issues)
            check(
                o?.isTrouble == trouble,
                "\(trouble ? "trouble" : "no trouble"): \(what) (\(o?.reports.count ?? -1) reports, weight \(o?.points ?? -1))"
            )
        }
        let filled =
            "### Description\nThe panel is cut off.\n### macOS Version\n26.7\n### Petit Mac Version or Commit\n0.2.5\n### Relevant Logs\nGame: 1.1.0"
        is_(true, "one says in the title that the new version crashes", [issue("1.1.0 crashes on launch")])
        is_(
            true, "two people can't start it and name it in the text",
            [issue("Game stuck at start", filled), issue("Black screen", filled)])
        is_(true, "one report that others agree with", [issue("Crash after login", filled, likes: 5)])
        is_(true, "in Chinese", [issue("1.1.0 打不开")])
        is_(false, "nobody has reported anything", [])
        is_(
            false, "many reports of small flaws, all with the version in the form",
            (0..<12).map { issue("The overlay doesn't hide \($0)", filled) })
        is_(false, "one crash report with the version in its text", [issue("Crash after an update of macOS", filled)])
        is_(false, "the same person twice", [issue("Crash 1", filled, by: 5), issue("Crash 2", filled, by: 5)])
        is_(false, "a question without a label", [issue("When does 1.1.0 start?")])
        is_(
            false, "a wish or a question",
            [
                issue("1.1.0 can't show the events", labels: ["enhancement"]),
                issue("When does 1.1.0 start?", labels: ["question"]),
            ])
        is_(false, "a change to the code", [issue("Fix crash with 1.1.0", more: ",\"pull_request\":{}")])
        is_(false, "a closed one", [issue("1.1.0 crashes").replacingOccurrences(of: "\"open\"", with: "\"closed\"")])
        is_(false, "another version", [issue("1.0.0 crashes"), issue("Crash with 1.2.0")])
        is_(false, "the version without any trouble", [issue("Play time in 1.1.0")])
        is_(
            false, "two people name it in the title for small flaws",
            [issue("Play time is not counted in 1.1.0"), issue("Old background picture with 1.1.0")])
        for title in ["Launcher window is too small with 1.1.0", "Language change is not saved in 1.1.0"] {
            is_(false, "\"\(title)\" speaks neither of a launch nor of a hang", [issue(title)])
        }
        for title in [
            "Game fails to launch after updating to 1.1.0", "Game hangs with 1.1.0", "Game not opening since 1.1.0",
        ] { is_(true, "\"\(title)\"", [issue(title)]) }
        var words = Report()
        words.versions.newest = "1.1.0"
        words.findings.others = read(
            (0..<10).map { issue("The overlay should hide \($0)", filled) } + [issue("1.1.0 crashes on launch")])
        check(
            words.stories.first?.text.hasPrefix(
                "An open report of other players at Petit Mac's page speaks of trouble with it.") == true,
            "only those that speak of trouble are counted as that: \(words.stories.first?.text ?? "")")
        func release(_ tag: String, _ body: String, _ more: String = "") -> String {
            "[{\"tag_name\":\"\(tag)\",\"name\":\"\(tag)\",\"body\":\"\(body)\"\(more)}]"
        }
        check(
            read([], release("v0.2.6", "Fixes the start of Petit Planet 1.1.0"))?.release == "0.2.6",
            "a newer Petit Mac that names the version")
        check(
            [
                release("v0.2.5", "Fixes Petit Planet 1.1.0"), release("v0.2.6", "Fixes the icon"),
                release("v0.2.6", "Tested with Petit Planet 1.1.0\\nFixes the icon"),
                release("v0.2.6", "Fixes Petit Planet 1.1.0", ",\"prerelease\":true"),
                release("<b>9</b>", "Fixes Petit Planet 1.1.0"),
            ]
            .allSatisfy { read([], $0)?.release == nil },
            "not the one you have, not one that says nothing about it or only that it was tested, not a trial, not a strange name"
        )
        for text in ["", "{\"message\":\"API rate limit exceeded\"}", "<html>", "[1]", "[[]]", "null"] {
            check(
                Others.read(issues: Data(text.utf8), releases: Data("[]".utf8), about: "1.1.0", petitMac: nil).map {
                    $0.reports.isEmpty
                } ?? true, "an answer like \(text.isEmpty ? "nothing" : text) does no harm")
        }
        let p = try home("others")
        var said: [Others?] = []
        for text in [nil, "<html>", "[]"] {
            if let text { try Data(text.utf8).write(to: URL(fileURLWithPath: p.home + "/stand-in-issues")) }
            Others.ask(p, about: "1.1.0") { said.append($0) }
        }
        check(
            wait(3) { said.count == 3 } && said.map { $0?.isRead } == [nil, false, true],
            "no answer, a useless one and a good one are told apart")

        var r = Report()
        r.versions.newest = "1.1.0"
        r.findings.others = Others(version: "1.1.0", reports: [3], points: 1)
        check(
            r.stories.isEmpty
                && r.newsLine == "1.1.0 is out, you have 1.0.0. One open report names it, which can be anything.",
            "a single report is only in the quiet line")
        r.findings.others = Others(version: "1.1.0", isRead: false)
        check(
            r.stories.isEmpty && r.newsLine == "1.1.0 is out, you have 1.0.0.",
            "without a usable answer nothing is claimed")
        r.findings.others = Others(version: "1.1.0", reports: [3, 4], points: 2)
        check(
            r.stories.map(\.title) == ["Trouble with Petit Planet 1.1.0?"]
                && r.stories[0].text.contains("Before you install it"),
            "trouble is told before you install it: \(r.stories[0].text)")
        r.installed = "1.1.0"
        r.findings.sessions = [Session(seconds: 900, version: "1.1.0", status: 0)]
        check(r.stories.isEmpty, "when it has run well here, others' trouble no longer counts")
        r.findings.sessions = []
        r.findings.others = Others(version: "1.1.0", release: "0.2.6")
        check(
            r.stories.map(\.title) == ["Update Petit Mac first"],
            "a newer Petit Mac for it is told: \(r.stories.first?.text ?? "")")
        r.petitMac = "0.2.6"
        check(r.stories.isEmpty, "until you have that one")
    }

    func starts() throws {
        func s(
            _ seconds: Double, _ status: Int32?, _ stage: Session.Stage = .draws, complaint: Bool = false,
            _ version: String = "1.1.0"
        ) -> Session { Session(seconds: seconds, version: version, status: status, stage: stage, complaint: complaint) }
        let code: (Int32) -> Int32 = { $0 << 8 }
        func said(_ all: [Session], usual: [Int32] = [0]) -> String {
            Session.failure(all, usual: usual).map { "\($0.1)" } ?? "fine"
        }
        for (what, all, expected) in [
            // What really happened here: sessions of 4, 15, 48 and 24 minutes, all quit from the Dock.
            ("four minutes, quit from the Dock", [s(233, 0)], "fine"),
            ("the evening's sessions", [s(233, 0), s(900, 0), s(2880, 0), s(1465, 0)], "fine"),
            ("just looked in", [s(20, 0)], "fine"), ("quit before the first image", [s(8, 0, .loaded)], "fine"),
            ("Force Quit after two minutes", [s(120, 9)], "fine"), ("shut down with the Mac", [s(40, 15)], "fine"),
            ("Stop Game in Petit Mac", [s(100, 0)], "fine"), ("nobody saw how it ended", [s(30, nil)], "fine"),
            ("crash after an hour", [s(3600, 11)], "fine"),
            ("a library that says nothing about the picture", [s(30, 0, .unknown)], "fine"),
            // A first start that goes wrong.
            ("the protection complains", [s(40, 0, complaint: true)], "complaint"),
            ("also in a version that ran before", [s(1200, 0), s(40, 0, complaint: true)], "complaint"),
            ("a complaint after an hour of play", [s(3600, 0, complaint: true)], "fine"),
            ("it crashes at once", [s(12, 11)], "ended"), ("it ends with an error", [s(40, code(5))], "ended"),
            ("it ends with an error before the first image", [s(3, code(53), .loaded)], "dark"),
            ("a black screen until you force it to quit", [s(150, 9, .image)], "dark"),
            ("no image at all", [s(90, 0, .loaded)], "dark"),
            // A version that has run well may end badly once.
            ("one bad end after good ones", [s(1200, 0), s(30, 11)], "fine"),
            ("two in a row", [s(1200, 0), s(30, 11), s(30, 11)], "ended"),
            ("two with a good one between", [s(1200, 0), s(30, 11), s(1300, 0), s(30, 11)], "fine"),
            ("the last start went well", [s(40, code(5)), s(1200, 0)], "fine"),
            ("good ones of the version before don't count", [s(1200, 0, .draws, "1.0.0"), s(30, 11)], "ended"),
        ] as [(String, [Session], String)] {
            let now = said(all)
            check(now == expected, "\(what): \(now)")
        }
        check(
            said([s(100, code(3))], usual: []) == "fine" && said([s(100, code(3))], usual: [0, 3]) == "fine"
                && said([s(100, code(3))], usual: [0]) == "ended",
            "an exit code counts only when others are known to be the usual ones")
        var f = Findings()
        for i in 0..<30 { f.add(s(400, code(Int32(i % 12)))) }
        check(f.sessions.count == 10 && f.usualEnds.count == 8, "only the last sessions are kept")
        var r = Report()
        r.installed = "1.1.0"
        r.petitMac = nil
        r.findings.sessions = [s(41, 0, complaint: true)]
        check(
            r.stories.map(\.title) == ["Petit Planet 1.1.0 did not start"], "it is told: \(r.stories.first?.text ?? "")"
        )
        r.findings.sessions = [s(240, 11)]
        check(
            r.stories.map(\.title) == ["Petit Planet 1.1.0 ended too soon"],
            "also after some minutes: \(r.stories.first?.words ?? "")")
        r.petitMac = "0.2.6"
        check(r.stories.isEmpty, "until Petit Mac")
        r.petitMac = nil
        r.app = "new"
        check(r.stories.isEmpty, "or Petit Boost is another one")
        r.app = nil
        r.installed = "1.1.1"
        check(r.stories.isEmpty, "or the game")

        let day = Calendar.current.startOfDay(for: Date())
        let ids = [0.1, 6, 12, 18, 22.5, 26].map {
            Story.failed(Session(started: day.addingTimeInterval($0 * 3600), version: "1.1.0"), .ended).id
        }
        check(
            Set(ids.dropLast()).count == 1 && Set(ids).count == 2,
            "told once a day, and your day counts, not the one in London")
        check(
            s(12, 11).end == "crashed, signal 11" && s(12, 9).end == "closed from outside, signal 9"
                && s(12, nil).end == "not known how", "in the report a crash looks different from Force Quit")

        // How macOS tells the way a program ended, also one that we did not start. No real crash here: macOS would
        // write a report about it each time.
        try makeFolder(base)
        for (words, sign, expected) in [
            ("sleep 0.3; exit 5", nil, "exit code 5"), ("sleep 0.3", nil, "exit code 0"),
            ("sleep 20", SIGKILL, "closed from outside, signal 9"),
            ("sleep 20", SIGTERM, "closed from outside, signal 15"),
        ] as [(String, Int32?, String)] {
            guard
                let pid = pid_t(
                    PetitBoost.run(
                        "/bin/sh",
                        [
                            "-c",
                            "ulimit -c 0; (exec 2>/dev/null; \(sign == nil ? words : "exec " + words)) >/dev/null & echo $!",
                        ]
                    ).output.trimmingCharacters(in: .whitespacesAndNewlines))
            else {
                check(false, "a program to follow")
                continue
            }
            let watch = GameWatch()
            watch.follow(pid)
            usleep(200_000)
            if let sign { kill(pid, sign) }
            _ = wait(3) { Playing.name(pid) == nil }
            let end = watch.finish()
            check(
                end?.end == expected && end!.seconds < 3 && watch.finish() == nil,
                "how a program ended: \(end?.end ?? "?")")
        }

        // The game itself, played by a copy of this program.
        let p = try home("starts")
        let room = Newsroom(p)
        var notes: [String] = []
        try makeFolder(p.support)
        try Data().write(to: URL(fileURLWithPath: p.loginItem))
        try playedVersion(p, "1.1.0")
        room.ask = { $0(nil) }
        room.again = 1000
        room.askOthers = { _, answer in answer(nil) }
        room.notify = { notes.append($0.id) }
        room.petitMacIsInFront = { false }
        func play(_ seconds: Int, _ code: Int32, complaint: Bool = false, log: String? = nil) throws {
            let game = try pretend(
                p, "lib/wine/x86_64-unix/wine", named: #"C:\Test\PetitPlanet.exe"#, "\(seconds)", "\(code)")
            room.follow(Playing(p))
            if complaint {
                try Data("x".utf8).write(to: URL(fileURLWithPath: p.home + "/Games/Petit Planet/driverError.log"))
            }
            if let log { try log.write(toFile: p.gameLog, atomically: true, encoding: .utf8) }
            waitpid(game, nil, 0)
            started.removeAll { $0 == game }
            _ = wait(3) { Playing(p).isIdle }
            room.follow(Playing(p))
            room.lookNow()
        }
        let build = package.info["PetitBoostLibraryBuild"] as? String ?? "?"
        try play(1, 0, log: "Petit Boost \(build)\nloaded, waiting for the first image\n")
        check(
            notes.isEmpty && Findings.load(p).sessions.last?.stage == .loaded
                && Findings.load(p).sessions.last?.code == 0, "a short look is noted, not told")
        try play(
            1, 7,
            log:
                "Petit Boost \(build)\nloaded, waiting for the first image\nthe first image is made\ntexture reads: active\n"
        )
        check(
            notes.count == 1 && Report(p).stories.map(\.title) == ["Petit Planet 1.1.0 showed no picture"],
            "a start that ends with an error before it draws is told: \(Report(p).stories.first?.text ?? "")")
        notes = []
        try play(1, 0, complaint: true)
        check(
            notes.isEmpty && Report(p).stories.map(\.title) == ["Petit Planet 1.1.0 did not start"],
            "the next one on the same day is only in the panel")
        try play(
            1, 0,
            log:
                "Petit Boost \(build)\nloaded, waiting for the first image\nthe first image is made\ntexture reads: active\nfits: the game draws\n"
        )
        check(
            Report(p).stories.isEmpty && Findings.load(p).sessions.last?.stage == .draws,
            "a start that goes well ends it")
        try files.setAttributes(
            [.modificationDate: Date().addingTimeInterval(86400)],
            ofItemAtPath: p.home + "/Games/Petit Planet/driverError.log")
        try play(1, 0)
        check(
            Findings.load(p).sessions.last?.complaint == false,
            "an old error file from before the clock was set back is no complaint")
        let first = try pretendGame(p)
        let server = try pretendServer(p)
        room.follow(Playing(p))
        try "Petit Boost \(build)\nloaded, waiting for the first image\nthe first image is made\n".write(
            toFile: p.gameLog, atomically: true, encoding: .utf8)
        end(first)
        _ = wait(1.5) { false }
        let second = try pretendGame(p)
        try "Petit Boost \(build)\nloaded, waiting for the first image\n".write(
            toFile: p.gameLog, atomically: true, encoding: .utf8)
        room.follow(Playing(p))
        check(
            Findings.load(p).sessions.last?.stage == .unknown,
            "when the game is started again at once, the log of the new start says nothing about the one before")
        end(second)
        end(server)
        _ = wait(3) { Playing(p).isIdle }
        room.follow(Playing(p))
        check(Findings.load(p).sessions.last?.stage == .loaded, "but about the new one")
        let running = try pretendGame(p)
        room.follow(Playing(p))
        try playedVersion(p, "1.2.0")
        end(running)
        _ = wait(3) { Playing(p).isIdle }
        room.follow(Playing(p))
        check(
            Findings.load(p).sessions.last?.version == "1.1.0",
            "an update that is installed while the game still runs is not what was played")
        try playedVersion(p, "1.1.0")
        let old = Findings.load(p).sessions.count
        try p.set(.news, on: false)
        try play(1, 7)
        check(Findings.load(p).sessions.count == old, "switched off, nothing is noted")
    }

    func speedups() throws {
        let p = try home("speedups")
        let build = package.info["PetitBoostLibraryBuild"] as? String ?? "?"
        func log(_ lines: String..., by: String? = nil) throws {
            try
                "Petit Boost \(by ?? build)\nloaded, waiting for the first image\nthe first image is made\ntexture reads: active\nfits: the game draws\n\(lines.joined(separator: "\n"))\n"
                .write(toFile: p.gameLog, atomically: true, encoding: .utf8)
        }
        func line(_ seen: Int, _ minutes: Int = 5) -> String {
            "fits: \(seen) of 41 usual shaders, 640 in all, after \(minutes) minutes"
        }
        // The four sessions that were recorded had all 41 in the end, and in any five minutes at least 37.
        for (seen, isLow, isBad) in [
            (41, false, false), (40, false, false), (37, false, false), (31, false, false), (30, true, false),
            (26, true, false), (21, true, false), (20, true, true), (12, true, true), (0, true, true),
        ] {
            try log(line(seen))
            var fits = LibraryLog(p)?.fits
            check(
                fits?.seen == seen && fits?.made == 640 && fits?.isLow == isLow && fits?.isBad == isBad,
                "\(seen) of 41 shaders that were always there: \(isBad ? "Petit Boost needs an update" : isLow ? "unusual, so the next session decides" : "fine")"
            )
            fits?.again = true
            check(
                fits?.isBad == isLow,
                "and the second time in a row: \(isLow ? "Petit Boost needs an update" : "still fine")")
        }
        try log(line(20), "fits: without ps_00000001 ps_00000002", line(39, 10), "fits: without ps_00000003")
        var fits = LibraryLog(p)?.fits
        check(
            fits?.isBad == false && fits?.minutes == 10 && fits?.without == "ps_00000003",
            "the last line counts: some shaders come only later")
        try log()
        check(LibraryLog(p)?.fits == nil && LibraryLog(p)?.stage == .draws, "only the title screen: no claim")
        try log("fits: 15 of 41 usual shaders, 200 in all, after 5 minutes", "fits: without ps_00000001")
        check(LibraryLog(p)?.fits == nil && LibraryLog(p)?.stage == .draws, "nor from a small place with few shaders")
        try log(line(3), by: "1.0 (an older one)")
        fits = LibraryLog(p)?.fits
        check(
            fits?.library == "1.0 (an older one)" && LibraryLog(p)?.stage == .unknown,
            "a library from before the update says so")
        for text in [
            "", "something else\n\(line(1))", "Petit Boost \(build)\npaused after failed starts\n\(line(1))",
            "Petit Boost \(build)\nfits: 9 usual shaders\nfits: of of of\nfits: 1 of 2 usual shaders, 3 in all, after 99999999999999999999999 minutes",
        ] {
            try text.write(toFile: p.gameLog, atomically: true, encoding: .utf8)
            check(
                LibraryLog(p)?.fits == nil,
                "no claim from \(text.isEmpty ? "an empty log" : "a log like \"\(text.prefix(40).replacingOccurrences(of: "\n", with: " "))\"")"
            )
        }
        try log(line(12))
        check(LibraryLog(p, since: Date().addingTimeInterval(60)) == nil, "nor from a log of an earlier start")

        try makeFolder(p.support)
        try Data().write(to: URL(fileURLWithPath: p.loginItem))
        let room = Newsroom(p)
        var notes: [String] = []
        room.ask = { $0(nil) }
        room.again = 1000
        room.notify = { notes.append($0.id) }
        room.petitMacIsInFront = { false }
        func play(_ seen: Int, from first: Int = 0) throws {
            let game = try pretendGame(p)
            room.follow(Playing(p))
            try log(
                line(seen),
                "fits: without "
                    + (seen..<41).map { String(format: "ps_%08x", $0 - seen + first) }.joined(separator: " "))
            end(game)
            _ = wait(3) { Playing(p).isIdle }
            room.follow(Playing(p))
            room.lookNow()
        }
        try play(41)
        check(
            notes.isEmpty && Report(p).stories.isEmpty, "after a normal session: silence, in every version of the game")
        try play(12)
        check(
            notes == ["slower 1.0.0 \(build)"],
            "after an update that changed the shaders: \(Report(p).stories.first?.text ?? "")")
        try play(11)
        check(notes.count == 1, "told once")
        try play(38)
        check(Report(p).stories.isEmpty, "gone when most of them are there again")
        notes = []
        try play(26)
        check(
            notes.isEmpty && Report(p).stories.isEmpty && Findings.load(p).fits?.isLow == true,
            "one unusual session, for example in a new place: silence")
        try play(39)
        try play(26)
        check(notes.isEmpty && Report(p).stories.isEmpty, "also when it happens now and then")
        try play(26)
        try play(27, from: 20)
        check(notes.isEmpty && Report(p).stories.isEmpty, "or in two places that lack different ones")
        try play(41)
        try playedVersion(p, "1.1.0")
        try play(26)
        check(
            notes.isEmpty && Report(p).stories.isEmpty,
            "the first session of a new version doesn't count as the second one")
        try play(25)
        check(notes == ["slower 1.1.0 \(build)"], "but two in a row are told")
        var r = Report(p)
        r.findings.fits = .init(seen: 1, usual: 41, made: 600, minutes: 5, library: build, written: Date())
        check(r.stories.count == 1, "it counts for this library")
        r.library = "newer"
        check(r.stories.isEmpty, "and not after Petit Boost was updated")

        // Petit Mac brings another Wine with the same graphics layer, or macOS is updated: parts that don't know it do
        // nothing.
        try log(
            "window: ready", "pointer: this version of Wine is different, doing nothing",
            "timers: this Wine is built differently, doing nothing", "depth: an error, doing nothing from now on")
        check(
            LibraryLog(p)?.idle == [.pointer, .timer] && LibraryLog(p)?.stage == .draws,
            "parts of the library that did nothing are found by their switches")
        try "Petit Boost \(build)\nwindow: ready\nthis macOS version is different, the graphics part does nothing\n"
            .write(toFile: p.gameLog, atomically: true, encoding: .utf8)
        check(
            LibraryLog(p)?.idle == [.graphics] && LibraryLog(p)?.stage == .unknown,
            "also when it is the whole graphics part")
        try "Petit Boost \(build)\npaused after failed starts, doing nothing\n".write(
            toFile: p.gameLog, atomically: true, encoding: .utf8)
        check(LibraryLog(p)?.idle == [], "but not when the library switched itself off, which has its own words")
        func play(with line: String) throws {
            let game = try pretendGame(p)
            room.follow(Playing(p))
            try log(line)
            end(game)
            _ = wait(3) { Playing(p).isIdle }
            room.follow(Playing(p))
            room.lookNow()
        }
        try play(41)
        notes = []
        try play(with: "pointer: this version of Wine is different, doing nothing")
        check(
            notes == ["idle 0.2.5 \(package.build) pointer"],
            "that is told after the first start: \(Report(p).stories.first?.text ?? "")")
        try play(with: "pointer: this version of Wine is different, doing nothing")
        check(notes.count == 1, "once")
        check(
            Letter.text(Report(p), p).contains("pointer: this version of Wine is different"), "and the report says why")
        r = Report(p)
        r.petitMac = "0.2.7"
        check(r.stories.isEmpty, "until Petit Mac")
        r = Report(p)
        r.app = "new"
        check(r.stories.isEmpty, "or Petit Boost is another one")
        try play(with: "pointer: ready, no resistance at the edge")
        check(Report(p).stories.isEmpty, "or the part works again")
        try play(with: "pointer: this version of Wine is different, doing nothing")
        Newsroom.markRead(Report(p).unread, p)
        notes = []
        (["CFBundleShortVersionString": "0.2.6"] as NSDictionary).write(
            toFile: p.home + "/Applications/PetitMac.app/Contents/Info.plist", atomically: true)
        try play(with: "pointer: this version of Wine is different, doing nothing")
        check(
            notes == ["idle 0.2.6 \(package.build) pointer"],
            "after Got It the next Petit Mac that stops the same part is told again")
        // A Petit Mac that starts the game in another way: our library is in place, but nobody loads it, so the log is
        // still the one of an earlier start.
        func playWithout() throws {
            try log("window: ready")
            try files.setAttributes([.modificationDate: Date() - 3600], ofItemAtPath: p.gameLog)
            let game = try pretendGame(p)
            room.follow(Playing(p))
            end(game)
            _ = wait(3) { Playing(p).isIdle }
            room.follow(Playing(p))
            room.lookNow()
        }
        notes = []
        try Layer(p).install()
        try playWithout()
        check(notes.isEmpty && Report(p).stories.isEmpty, "no word from the library in a short start means nothing")
        room.long = 0
        try p.set(.names, on: true)  // those have a program of their own and work without the library
        try playWithout()
        check(
            notes == ["idle 0.2.6 \(package.build) graphics window pointer dock timer"],
            "but in a long one all of its parts were missing: \(Report(p).stories.first?.text ?? "")")
        check(
            Letter.text(Report(p), p).contains("PetitBoost.txt, last written 2"),
            "and the report says how old the library's log is, because it is not the one of the last start")
        notes = []
        try play(with: "window: ready")
        check(Report(p).stories.isEmpty, "it is over when the library is there again")
        let first = try pretendGame(p)
        room.follow(Playing(p))
        end(first)
        let next = try pretendGame(p)
        try log("window: ready")
        try files.setAttributes([.modificationDate: Date() + 5], ofItemAtPath: p.gameLog)
        room.follow(Playing(p))
        end(next)
        check(
            Findings.load(p).sessions.last.map { $0.idle == nil } == true,
            "nothing is claimed when you start the game again at once, and its next start has already begun a new log")
        _ = wait(3) { Playing(p).isIdle }
        room.follow(Playing(p))
        try files.moveItem(atPath: p.runtime + "/dxmt", toPath: p.runtime + "/graphics")
        try playWithout()
        check(Report(p).stories.count == 1, "the same when Petit Mac keeps its graphics files in another place")
        try files.moveItem(atPath: p.runtime + "/graphics", toPath: p.runtime + "/dxmt")
        try Layer(p).remove()
        try playWithout()
        check(Report(p).stories.isEmpty, "not when Petit Boost was set up only while the game ran")
    }

    /// On a chip that is new to Petit Boost the game library finds out which of its parts are faster there, see
    /// trials.h.
    func newChip() throws {
        let p = try home("chip")
        let build = package.info["PetitBoostLibraryBuild"] as? String ?? "?"
        try makeFolder(p.support)
        try Data().write(to: URL(fileURLWithPath: p.loginItem))
        func text(_ trials: String?) throws -> String {
            try? files.removeItem(atPath: p.trials)
            try trials?.write(toFile: p.trials, atomically: true, encoding: .utf8)
            let text = Letter.text(Report(p), p)
            let part = text.components(separatedBy: "This Mac:\n").last?.components(separatedBy: "\n\n").first ?? ""
            print(part.split(separator: "\n").map { "       \($0)" }.joined(separator: "\n"))
            return part
        }
        var mac = try text(nil)
        check(!Report(p).hasTrials, "on an M5 there are no trials")
        let system =
            mac.components(separatedBy: "macOS build ").last?.split(separator: "\n").first.map(String.init) ?? ""
        check(
            mac.contains("Apple ") && mac.contains(" GB of memory") && system.count > 3
                && mac.contains("- on: graphics")
                && mac.contains("in the game: nothing"), "the report names the chip, the memory, macOS and what is on")
        let mine = "Is each part faster?\nchip Apple M1 Pro, \(system), \(build)\n"
        mac = try text(
            mine + "water 3 14213 17345 1800000000\ncorner 3 9708 8216 1800000000\nclouds 1 9000 9010 1800000000\n")
        check(
            mac.contains("for Apple M1 Pro, \(system), \(build):\n")
                && mac.contains("water: 14.2 ms per frame with it, 17.3 without, 3.1 ms faster, on")
                && mac.contains(
                    "corner shading: 9.7 ms per frame with it, 8.2 without, slower on this chip, so it is off on purpose"
                )
                && mac.contains("clouds: 9.0 ms per frame with it, 9.0 without, not clear yet, on"),
            "and what was found out")
        check(Report(p).hasTrials, "then the panel offers Copy Report, also when nothing is wrong")
        try
            "Petit Boost \(build)\ntrial: corner is slower on this chip (9.7 ms per frame with it, 8.2 without), off from now on\ncompression: long test passed, 600 rounds in 9000 ms\ncorner: 3 images\nfits: 41 of 41 usual shaders, 500 in all, after 5 minutes\n"
            .write(toFile: p.gameLog, atomically: true, encoding: .utf8)
        let r = Report(p)
        check(
            r.stories.isEmpty && LibraryLog(p)?.idle.isEmpty == true && LibraryLog(p)?.fits?.isLow == false,
            "a part that is off on purpose is no reason to say that Petit Boost needs an update")
        check(
            Letter.text(r, p).contains("  trial: corner is slower on this chip")
                && Letter.text(r, p).contains("  compression: long test passed"), "the lines of the log are there, too")
        mac = try text(mine.replacingOccurrences(of: system, with: "20A1") + "water 3 14213 17345 1800000000\n")
        check(mac.contains("which is not used any more:"), "what was found out before an update of macOS is marked")
        try Data().write(to: URL(fileURLWithPath: p.support + "/off-corner"))
        check(try text(mine).contains("hidden switches: off-corner"), "hidden switches are named")
        for bad in [
            "", "\n\n", "water 3 14213 17345 1800000000", mine + "water 3 14213",
            mine + "water 9 1 1 1\nwater 3 -5 1 1\nwater 3 99999999999999999999 1 1\nsecret 3 1 1 1\nwater 3 nan 1 1\n",
            "chip `rm`|\u{1b}[31m\(p.home)/x\nwater x\n", String(repeating: "water 3 14213 17345 1\n", count: 500),
        ] {
            mac = try text(bad)
            check(
                !mac.contains("ms per frame") && !mac.contains(p.home)
                    && mac.unicodeScalars.allSatisfy { $0 == "\n" || (32...126).contains($0.value) },
                "a damaged file does no harm (\(bad.count) characters)")
        }
    }

    func letter() throws {
        let p = try home("letter")
        let made = try MadeUp(p)
        let model = Model(p)
        let build = package.info["PetitBoostLibraryBuild"] as? String ?? "?"
        try playedVersion(p, "1.1.0")
        try makeFolder(p.support)
        try Data().write(to: URL(fileURLWithPath: p.loginItem))
        try made.game(
            "UnityPlayer.dll",
            needs: [("evil|`$(name)\n\u{1b}[31m.dll", ["Do\u{7}it", String(repeating: "x", count: 3000)])])
        try
            "Petit Boost \(build)\nfits: the game draws\nswaps: 0066 failed in \(p.home)/secret and Z:\\Users\\somebody\\Games\nnothing special\npointer: this version of Wine is different, doing nothing\ncorner: 3 images, the original draws from now on\nwater: active, 0066 with its numbers written in from now on\n"
            .write(toFile: p.gameLog, atomically: true, encoding: .utf8)
        let room = Newsroom(p)
        room.ask = { $0(nil) }
        room.again = 1000
        room.petitMacIsInFront = { false }
        room.askOthers = { v, answer in answer(Others(version: v, reports: [12, 15], points: 2)) }
        room.gameChanged()
        _ = wait(5) {
            self.files.fileExists(atPath: p.letter) && Findings.load(p).others != nil && Findings.load(p).files != nil
        }
        model.look()
        model.copyReport()
        let text = (try? String(contentsOfFile: p.letter, encoding: .utf8)) ?? ""
        print(
            text.split(separator: "\n", omittingEmptySubsequences: false).map { "       " + $0.prefix(200) }.joined(
                separator: "\n"))
        check(
            text == (try? String(contentsOfFile: p.home + "/stand-in-clipboard", encoding: .utf8)) && model.copied,
            "Copy Report puts it on the clipboard and into the file")
        check(
            [
                "game 1.1.0", "made for \(Known.gameVersion)", "Petit Planet 1.1.0 may not start",
                "UnityPlayer.dll now asks for:", "#12 #15", "fits: the game draws", "swaps: 0066 failed",
                "Wine Wine 11",
            ].allSatisfy(text.contains), "it holds what is needed")
        check(
            text.contains("pointer: this version of Wine") && text.contains("corner: 3 images")
                && !text.contains("nothing special") && !text.contains("water: active"),
            "also the parts of the library that did nothing or gave up, and no other lines")
        check(
            !text.contains(p.home) && !text.contains(NSUserName()) && !text.contains("somebody")
                && !text.contains("/Users/"), "and nothing about you: your home folder is ~")
        check(
            text.unicodeScalars.allSatisfy { $0 == "\n" || (32...126).contains($0.value) } && text.count < 20_000,
            "names from outside can't do anything in it (\(text.count) characters)")
        var many = model.report
        many.findings.files?.judgement = Judgement(
            (0..<80).map { i in
                var p = Program(name: "New\(i).dll")
                p.gaps = (0..<200).map { .init(file: "kernel32.dll", function: "BrandNewFunction\($0)") }
                return p
            }, known: [])
        check(
            Letter.text(many, p).count < 30_000,
            "it stays short when a lot is missing (\(Letter.text(many, p).count) characters)")
        many.findings.others = nil
        let unasked = Letter.text(many, p)
        many.installed = Known.gameVersion
        many.versions.newest = Known.gameVersion
        check(
            unasked.contains("no answer from GitHub yet") && Letter.text(many, p).contains("not asked, because"),
            "it says why there are no reports of other players")
        check(model.report.unread.count == 1, "you have not answered yet")
        model.read()
        check(model.report.unread.isEmpty && model.report.stories.count == 1, "Got It is remembered")
        for sample in Snapshot.more where sample.report.stories.contains(where: { !$0.isState }) {
            for s in sample.report.stories {
                print("       \(sample.name): \(s.words)")
                check(
                    !s.title.isEmpty && s.text.count < 420,
                    "\(sample.name) fits into the panel (\(s.text.count) characters)")
            }
        }
        check(
            Snapshot.more.filter { ["new-game", "game-changed", "announced"].contains($0.name) }.allSatisfy {
                $0.report.stories.isEmpty
            }, "harmless updates have no story")
    }

    /// A small game and a small Wine that exist only in lists: enough to look at, nothing to run.
    struct MadeUp {
        let folder: String, windows: String

        init(_ p: Places) throws {
            folder = p.home + "/Games/Petit Planet"
            windows = p.wine + "/lib/wine/x86_64-windows"
            try put()
            try "Wine 11".write(toFile: p.wine + "/version", atomically: true, encoding: .utf8)
        }

        /// Everything as it should be.
        func put() throws {
            for f in ["/PetitPlanet_Data/Plugins/x86_64", "/PetitPlanet_Data/Other"] { try makeFolder(folder + f) }
            try makeFolder(windows)
            let wine: [(String, Data)] = [
                ("ntdll.dll", MadeUp.program(offers: ["NtClose"])),
                ("kernel32.dll", MadeUp.program(offers: ["CreateFileW", "CloseHandle"], empty: ["Hollow"])),
                ("ucrtbase.dll", MadeUp.program(offers: ["malloc"])),
                ("user32.dll", MadeUp.program(offers: ["ShowWindow"])),
                ("ntoskrnl.exe", MadeUp.program(offers: ["ExFree"])),
                (
                    "apisetschema.dll",
                    MadeUp.program(groups: [
                        ("api-ms-win-core-file-l1-2", "kernel32.dll"), ("api-ms-win-crt-heap-l1-1", "ucrtbase.dll"),
                    ])
                ),
            ]
            for (name, data) in wine { try data.write(to: URL(fileURLWithPath: windows + "/" + name)) }
            try game("PetitPlanet.exe", needs: [("UnityPlayer.dll", ["UnityMain"])])
            try game(
                "UnityPlayer.dll", needs: [("KERNEL32.dll", ["CreateFileW"]), ("user32.dll", ["ShowWindow"])],
                offers: ["UnityMain"])
            try game("GameAssembly.dll", needs: [("baselib.dll", ["Baselib"]), ("kernel32", ["CloseHandle"])])
            try game("baselib.dll", offers: ["Baselib"])
            try game("HoYoKProtect.sys", needs: [("ntoskrnl.exe", ["ExFree"]), ("wdfldr.sys", ["WdfVersionBind"])])
            for name in ["ZFEmbedWeb", "zf_cef", "vulkan-1"] {
                try game("PetitPlanet_Data/Plugins/x86_64/\(name).dll", needs: [("kernel32.dll", ["CloseHandle"])])
            }
            for extra in [
                "NewStarter.dll", "PetitPlanet_Data/Plugins/x86_64/newshop.dll",
                "PetitPlanet_Data/Plugins/x86_64/HoYoChannel.dll", "PetitPlanet_Data/Other/Sidekick.dll", "Fresh.dll",
                "NewProtect.sys", "UnityCrashHandler64.exe",
            ] { unlink(folder + "/" + extra) }
        }

        func game(
            _ name: String, needs: [(String, [String])] = [], later: [(String, [String])] = [], offers: [String] = []
        ) throws {
            try MadeUp.program(
                needs: needs, later: later,
                offers: name == "UnityPlayer.dll" ? offers + ["UnityMain"].filter { !offers.contains($0) } : offers
            ).write(to: URL(fileURLWithPath: folder + "/" + name))
        }

        /// Builds a Windows program that holds nothing but the lists we read. `later`: what is looked for only when it
        /// is used, `empty`: functions known by name only, `groups`: names that stand for a group of functions.
        static func program(
            needs: [(String, [String])] = [], later: [(String, [String])] = [], offers: [String] = [],
            empty: [String] = [], groups: [(String, String)]? = nil, version: [Int]? = nil, made: Int = 1
        ) -> Data {
            // the head; the rest lies that much further up in memory
            var b = [UInt8](repeating: 0, count: 0x400)
            let up = 0xc00
            func n(_ v: Int, _ size: Int = 4) -> [UInt8] {
                (0..<size).map { $0 < 8 ? UInt8(truncatingIfNeeded: v >> (8 * $0)) : 0 }
            }
            func set(_ at: Int, _ v: Int, _ size: Int = 4) { b.replaceSubrange(at..<(at + size), with: n(v, size)) }
            func next() -> Int {
                while b.count % 8 != 0 { b.append(0) }
                return b.count + up
            }
            func put(_ bytes: [UInt8]) -> Int {
                let at = next()
                b += bytes
                return at
            }
            func text(_ s: String) -> Int { put(Array(s.utf8) + [0]) }
            func table(_ functions: [String]) -> Int {
                put(
                    functions.map {
                        $0.hasPrefix("#") ? Int.min | Int($0.dropFirst())! : put([0, 0] + Array($0.utf8) + [0])
                    }.flatMap { n($0, 8) } + n(0, 8))
            }
            var lists = [(Int, Int)](repeating: (0, 0), count: 16)
            if !needs.isEmpty {
                let all = needs.map { (table($0.1), text($0.0)) }
                lists[1] = (put(all.flatMap { n($0.0) + n(0, 8) + n($0.1) + n($0.0) } + n(0, 20)), 20)
            }
            if !later.isEmpty {
                let all = later.map { (table($0.1), text($0.0)) }
                lists[13] = (put(all.flatMap { n(1) + n($0.1) + n(0) + n($0.0) + n($0.0) + n(0, 12) } + n(0, 32)), 32)
            }
            if !offers.isEmpty || !empty.isEmpty {
                let spots =
                    offers.map { _ in put([0xc3]) }
                    + empty.map { name in
                        let word = text(name)
                        let at = next()
                        return put(
                            [0x48, 0x83, 0xec, 0x28, 0x48, 0x8d, 0x15] + n(word - at - 11)
                                + [UInt8](repeating: 0x90, count: 24))
                    }
                let words = (offers + empty).map(text)
                let places = put(spots.flatMap { n($0) })
                let names = put(words.flatMap { n($0) })
                let numbers = put((0..<words.count).flatMap { n($0, 2) })
                lists[0] = (
                    put(n(0, 16) + n(1) + n(spots.count) + n(words.count) + n(places) + n(names) + n(numbers)), 40
                )
            }
            if let v = version {
                let at = next()
                let folder = 0x8000_0000
                let level = { (id: Int, to: Int) in n(0, 14) + n(1, 2) + n(id) + n(to) }
                lists[2] = (
                    put(
                        level(16, folder | 24) + level(1, folder | 48) + level(1033, 72) + n(at + 88) + n(92) + n(0, 8)
                            + n(0, 40) + n(0xfeef_04bd) + n(0x10000) + n(v[1], 2) + n(v[0], 2) + n(v[3], 2) + n(v[2], 2)
                            + n(0, 36)), 180
                )
            }
            var parts = [(".rdata", 0x1000, b.count - 0x400, 0x400)]
            if let groups {
                var words: [UInt8] = []
                let start = 28 + 44 * groups.count
                func word(_ s: String) -> (Int, Int) {
                    let u = s.utf16.flatMap { n(Int($0), 2) }
                    defer { words += u }
                    return (start + words.count, u.count)
                }
                let all = groups.map { (word($0.0 + "-0"), word($0.1)) }
                let table =
                    n(6) + n(0, 8) + n(groups.count) + n(28) + n(0, 8)
                    + all.enumerated().flatMap { i, g in
                        n(0) + n(g.0.0) + n(g.0.1) + n(g.0.1 - 4) + n(28 + 24 * groups.count + 20 * i) + n(1)
                    } + all.flatMap { n(0, 12) + n($0.1.0) + n($0.1.1) } + words
                _ = next()
                parts.append((".apiset", 0x10_0000, table.count, b.count))
                b += table
            }
            set(0, 0x5a4d, 2)
            set(0x3c, 0x80)
            set(0x80, 0x4550)
            set(0x84, 0x8664, 2)
            set(0x86, parts.count, 2)
            set(0x88, made)
            set(0x94, 240, 2)
            set(0x98, 0x20b, 2)
            set(0x98 + 56, 0x20_0000)
            set(0x98 + 108, 16)
            for (i, l) in lists.enumerated() {
                set(0x98 + 112 + 8 * i, l.0)
                set(0x98 + 116 + 8 * i, l.1)
            }
            for (i, p) in parts.enumerated() {
                let at = 0x188 + 40 * i
                b.replaceSubrange(at..<(at + p.0.utf8.count), with: Array(p.0.utf8))
                set(at + 8, p.2)
                set(at + 12, p.1)
                set(at + 16, p.2)
                set(at + 20, p.3)
            }
            return Data(b)
        }
    }
}
