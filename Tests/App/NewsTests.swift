import AppKit

/// Versions of the game, and what is told about them.
extension SelfTest {
    func answer(_ main: String, _ next: String? = nil, game: String = VersionService.game) -> Data {
        let coming = next.map { "{\"tag\":\"\($0)\",\"branch\":\"predownload\"}" } ?? "null"
        return Data(
            "{\"retcode\":0,\"message\":\"OK\",\"data\":{\"game_branches\":[{\"game\":{\"id\":\"other\"},\"main\":{\"tag\":\"9.9\"}},{\"game\":{\"id\":\"\(game)\",\"biz\":\"x\"},\"main\":{\"tag\":\"\(main)\",\"diff_tags\":[]},\"pre_download\":\(coming)}]}}"
                .utf8)
    }

    func versions() throws {
        for (a, b, newer) in [
            ("1.10", "1.9", true), ("1.9", "1.10", false), ("1.0", "1.0.0", false), ("1.0.1", "1.0", true),
            ("1.0.0", "1.0.0", false), ("2", "1.9.9", true), ("0.9", "1.0", false), ("1.1b", "1.1", true),
            ("1.1b", "1.1b", false),
        ] {
            check(Versions.isNewer(a, than: b) == newer, "\(a) is \(newer ? "" : "not ")newer than \(b)")
        }
        let good = VersionService.read(answer("1.1.0", "1.2.0"))
        let plain = VersionService.read(answer("1.1.0"))
        check(
            good?.newest == "1.1.0" && good?.announced == "1.2.0" && plain?.newest == "1.1.0"
                && plain?.announced == nil, "an answer is read, with and without an announced version")
        let strange = [
            Data(), Data("<html>Sign in to this Wi-Fi</html>".utf8), Data("{}".utf8), Data("[1,2]".utf8),
            Data("{\"data\":{\"game_branches\":7}}".utf8),
            Data("{\"data\":{\"game_branches\":[{\"game\":{\"id\":\"\(VersionService.game)\"},\"main\":null}]}}".utf8),
            answer("1.1.0", game: "another"), answer("<b>1.1</b>"), answer(""),
            answer(String(repeating: "1.", count: 40)), Data(count: 2 << 20),
        ]
        check(strange.allSatisfy { VersionService.read($0) == nil }, "anything else is no answer")
        func stories(_ change: (inout Report) -> Void) -> [String] {
            var r = Report()
            change(&r)
            return r.stories.map(\.id)
        }
        check(
            stories { $0.versions.newest = "1.0.0" }.isEmpty && stories { _ in }.isEmpty,
            "nothing to tell when you have the newest version, or while nobody knows")
        check(
            stories { $0.versions.newest = "1.1.0" }.isEmpty
                && stories {
                    $0.versions.newest = "1.1.0"
                    $0.installed = "1.1.0"
                }.isEmpty
                && stories {
                    $0.versions.newest = "1.0.0"
                    $0.versions.announced = "1.1.0"
                }.isEmpty,
            "a version that is out, installed or announced is no news by itself")
        check(
            stories {
                $0.layer = .unknown
                $0.petitMac = "0.3.0"
                $0.versions.newest = "1.1.0"
            } == ["petit mac 0.3.0"], "Petit Mac brings files we don't know")
        check(stories { $0.paused = true } == ["paused"], "the fixes switched themselves off")
        check(
            stories {
                $0.on[.news] = false
                $0.paused = true
            }.isEmpty
                && stories {
                    $0.isSetUp = false
                    $0.paused = true
                }.isEmpty, "nothing when switched off or not set up")
        var ahead = Report()
        ahead.installed = "1.0.1"
        ahead.versions.newest = "1.0.0"
        ahead.versions.checked = Date()
        check(ahead.newsLine == "1.0.1 is installed. Not checked yet.", "Petit Mac can be ahead of the last answer")
        ahead = Report()
        ahead.versions.newest = "1.0.0"
        ahead.versions.announced = "1.1.0"
        ahead.versions.checked = Date()
        check(
            ahead.newsLine.hasPrefix("1.0.0 is the newest, 1.1.0 is announced. Checked "),
            "an announced version is only in the quiet line")
        var none = Report()
        none.installed = nil
        check(none.newsLine.contains("doesn't say"), "a game without a version")
        none.files = .notInstalled
        check(none.newsLine == "The game isn't installed yet.", "no game")
        let p = try home("versions")
        check(Versions.installed(p) == "1.0.0", "the installed version is read from Petit Mac's note")
        for text in [
            "", "{", "{\"installedVersion\": 3}", "{\"installedVersion\": \"\"}",
            "{\"installedVersion\": \"1.0.0\", \"status\": \"notInstalled\"}", "[]",
        ] {
            try Data(text.utf8).write(to: URL(fileURLWithPath: p.gameRecord))
            check(Versions.installed(p) == nil, "a note like \(text.isEmpty ? "an empty file" : text) names none")
        }
        try makeFolder(p.support)
        try Data("{\"newest\":".utf8).write(to: URL(fileURLWithPath: p.versions))
        check(Versions.load(p) == Versions() && Findings.load(p) == Findings(), "a damaged memory is a new start")
    }

    /// Behind a proxy that wants a password, macOS asked for it in a window of its own. Here only the rules are looked
    /// at, without any network: a real try would open that window if they were wrong.
    func quietQuestions() throws {
        final class Nobody: NSObject, URLAuthenticationChallengeSender {
            func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
            func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
            func cancel(_ challenge: URLAuthenticationChallenge) {}
        }
        let session = VersionService.session()
        let plain = session.configuration
        defer { session.invalidateAndCancel() }
        let first = "_preventsSystemHTTPProxyAuthentication"
        let second = "_preventsAppSSO"
        func isOn(_ name: String, _ c: URLSessionConfiguration) -> Bool {
            c.responds(to: NSSelectorFromString(name)) && c.value(forKey: name) as? Bool == true
        }
        check(
            isOn(first, plain) && plain.connectionProxyDictionary == nil
                || plain.connectionProxyDictionary?.isEmpty == true,
            "with a proxy from macOS' settings, macOS leaves its question to us; otherwise there is no proxy")
        check(
            isOn(second, plain) || !plain.responds(to: NSSelectorFromString(second)), "no sign-in window of a company")
        check(
            plain.urlCredentialStorage == nil && plain.httpCookieStorage?.cookies?.isEmpty != false
                && plain.urlCache == nil, "no passwords, cookies or answers are kept")
        let other = URLSessionConfiguration.ephemeral
        VersionService.Quiet.prepare(other, ["_noSuchSwitch", second])
        check(other.connectionProxyDictionary?.isEmpty == true, "a macOS without the switch: no proxy at all")
        let task = session.dataTask(with: VersionService.url)  // never started
        func reply(_ space: URLProtectionSpace) -> URLSession.AuthChallengeDisposition? {
            var said: URLSession.AuthChallengeDisposition?
            (session.delegate as? VersionService.Quiet)?.urlSession(
                session, task: task,
                didReceive: URLAuthenticationChallenge(
                    protectionSpace: space, proposedCredential: nil, previousFailureCount: 0, failureResponse: nil,
                    error: nil, sender: Nobody())
            ) { how, who in
                said = who == nil ? how : nil
            }
            return said
        }
        let kinds = [
            NSURLAuthenticationMethodDefault, NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest,
            NSURLAuthenticationMethodHTMLForm, NSURLAuthenticationMethodNTLM, NSURLAuthenticationMethodNegotiate,
            NSURLAuthenticationMethodClientCertificate,
        ]
        for kind in kinds {
            let server = URLProtectionSpace(
                host: "example.org", port: 443, protocol: "https", realm: "x", authenticationMethod: kind)
            let proxy = URLProtectionSpace(
                proxyHost: "127.0.0.1", port: 8080, type: NSURLProtectionSpaceHTTPSProxy, realm: "x",
                authenticationMethod: kind)
            check(
                reply(server) == .cancelAuthenticationChallenge && reply(proxy) == .cancelAuthenticationChallenge,
                "\(kind.replacingOccurrences(of: "NSURLAuthenticationMethod", with: "")): a server or proxy that wants it ends our question"
            )
        }
        check(
            reply(
                URLProtectionSpace(
                    host: "example.org", port: 443, protocol: "https", realm: nil,
                    authenticationMethod: NSURLAuthenticationMethodServerTrust)) == .performDefaultHandling,
            "the server's own certificate is checked as usual")
        // addresses instead of names, so that nobody is asked for them
        var own: UnsafeMutablePointer<ifaddrs>?
        var near: [String] = []
        getifaddrs(&own)
        defer { freeifaddrs(own) }
        for i in own.map({ Array(sequence(first: $0, next: \.pointee.ifa_next)) }) ?? []
        where i.pointee.ifa_flags & UInt32(IFF_BROADCAST) != 0
            && i.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_INET)
        {
            var text = [CChar](repeating: 0, count: 64)
            getnameinfo(i.pointee.ifa_addr, 16, &text, 64, nil, 0, NI_NUMERICHOST)
            near.append(String(cString: text))
        }
        let none = [:] as CFDictionary
        let proxy = ["HTTPSEnable": 1, "HTTPSProxy": "proxy.example.org", "HTTPSPort": 8080] as CFDictionary
        check(
            near.allSatisfy { !VersionService.isFarAway(URL(string: "https://\($0)/")!, none) },
            "a server in your own network is not asked (\(near.count) networks here)")
        check(
            near.allSatisfy { VersionService.isFarAway(URL(string: "https://\($0)/")!, proxy) },
            "behind a proxy only the proxy goes there")
        check(
            ["1.1.1.1", "[2606:4700::1111]", "127.0.0.1"].allSatisfy {
                VersionService.isFarAway(URL(string: "https://\($0)/")!, none)
            } && !VersionService.isFarAway(URL(string: "https://no.such.name.invalid/")!, none),
            "one on the internet is; without a network nothing is")
    }

    func newsroom() throws {
        let p = try home("news")
        try makeFolder(p.support)
        try Data().write(to: URL(fileURLWithPath: p.loginItem))
        var service: VersionService.Answer? = ("1.0.0", nil)
        var asked = 0
        var about: [String] = []
        var trouble: Set<String> = []
        var refuses = false
        var notes: [String] = []
        var panels = 0
        var front = false
        let room = Newsroom(p)
        room.ask = { answer in
            asked += 1
            let now = service
            DispatchQueue.main.async { answer(now) }
        }
        room.askOthers = { version, answer in
            about.append(version)
            let bad = trouble.contains(version)
            let no = refuses
            DispatchQueue.main.async {
                answer(
                    no
                        ? Others(version: version, isRead: false)
                        : Others(version: version, reports: bad ? [7, 9] : [], points: bad ? 2 : 0))
            }
        }
        room.notify = { notes.append($0.id) }
        room.popUp = { panels += 1 }
        room.petitMacIsInFront = { front }
        func settle() { _ = wait(0.3) { false } }
        func state() -> String {
            settle()
            defer {
                asked = 0
                notes = []
                panels = 0
            }
            return "\(asked) asked, \(notes.joined(separator: "+")) told, \(panels) shown"
        }
        func hours(_ n: Double) {
            var f = Findings.load(p)
            f.others?.asked = Date().addingTimeInterval(-n * 3600)
            f.save(p)
        }
        room.look(ifOlderThan: Newsroom.pause)
        check(
            state() == "1 asked,  told, 0 shown" && Versions.load(p).newest == "1.0.0" && about.isEmpty,
            "asks at the start; no news, and nobody asks other players")
        room.look(ifOlderThan: Newsroom.pause)
        room.lookNow()
        check(state() == "0 asked,  told, 0 shown", "does not ask again so soon")
        service = ("1.0.0", "1.1.0")
        room.look(ifOlderThan: 0)
        check(state() == "1 asked,  told, 0 shown" && about.isEmpty, "an announced version is no news")
        service = ("1.1.0", nil)
        room.look(ifOlderThan: 0)
        _ = wait(0.3) { false }
        front = true
        room.petitMacOpened()
        _ = wait(1.6) { false }
        check(
            state() == "1 asked,  told, 0 shown" && about == ["1.1.0"],
            "a new version is no news either: no notification and no panel. Other players are asked once")
        check(
            Report(p).newsLine == "1.1.0 is out, you have 1.0.0. Nothing speaks against it so far.",
            "only the quiet line names it")
        front = false
        trouble = ["1.1.0", "1.2.0", "1.3.0"]
        hours(2.9)
        room.lookNow()
        let early = about.count
        hours(3.1)
        room.lookNow()
        check(
            state() == "0 asked, against 1.1.0 others told, 0 shown" && early == 1 && about.count == 2,
            "after three hours they are asked again, and trouble is told by macOS while Petit Mac is not in front")
        room.look(ifOlderThan: 0)
        room.lookNow()
        check(state() == "1 asked,  told, 0 shown", "but only once")
        refuses = true
        hours(3.1)
        room.lookNow()
        settle()
        refuses = false
        let restarted = Newsroom(p)
        restarted.ask = room.ask
        restarted.askOthers = room.askOthers
        restarted.notify = room.notify
        restarted.petitMacIsInFront = room.petitMacIsInFront
        restarted.lookNow()
        check(
            state() == "0 asked,  told, 0 shown" && about.count == 3 && Report(p).stories.count == 1,
            "without a usable answer from GitHub it waits just as long, also after a restart, and what was found before still counts"
        )
        front = true
        room.petitMacOpened()
        room.lookNow()
        _ = wait(1.6) { false }
        check(state() == "0 asked,  told, 1 shown", "when Petit Mac is opened, the panel shows it")
        room.lookNow()
        room.lookNow()
        check(state() == "0 asked,  told, 0 shown", "not again each time Petit Mac comes to the front")
        room.petitMacOpened()
        _ = wait(1.6) { false }
        check(state() == "0 asked,  told, 1 shown", "but again the next time it is opened, until you answer")
        Newsroom.markRead(Report(p).unread, p)
        room.petitMacOpened()
        _ = wait(1.6) { false }
        check(
            state() == "0 asked,  told, 0 shown" && Report(p).stories.count == 1 && Report(p).unread.isEmpty,
            "after your answer it only stays in the panel")
        try playedVersion(p, "1.1.0")
        room.gameChanged()
        check(
            state() == "0 asked,  told, 0 shown" && Report(p).stories.count == 1,
            "once the update is installed, the same is not told again")
        try playedVersion(p, "1.0.0")
        service = ("1.2.0", nil)
        front = false
        let game = try pretendGame(p)
        room.look(ifOlderThan: 0)
        room.lookNow()
        check(state() == "0 asked,  told, 0 shown", "nothing during play")
        end(game)
        room.look(ifOlderThan: 0)
        check(state() == "1 asked, against 1.2.0 others told, 0 shown", "afterwards it is made up for")
        service = nil
        room.look(ifOlderThan: 0)
        check(
            state() == "1 asked,  told, 0 shown" && Versions.load(p).newest == "1.2.0",
            "without an answer nothing changes")
        var now = Versions.load(p)
        now.checked = Date().addingTimeInterval(-2 * Newsroom.period)
        now.save(p)
        room.lookNow()
        check(state() == "1 asked,  told, 0 shown", "and the next occasion asks again")
        try p.set(.news, on: false)
        service = ("1.3.0", nil)
        front = true
        about = []
        room.look(ifOlderThan: 0)
        room.petitMacOpened()
        _ = wait(1.6) { false }
        check(state() == "0 asked,  told, 0 shown" && about.isEmpty, "switched off, it neither asks nor tells")
        try p.set(.news, on: true)
        room.look(ifOlderThan: 0)
        // removed while the answer is on its way
        try files.removeItem(atPath: p.loginItem)
        try files.removeItem(atPath: p.support)
        check(
            state() == "1 asked,  told, 0 shown" && !files.fileExists(atPath: p.support),
            "after everything was removed, a late answer is not kept")
        room.look(ifOlderThan: 0)
        check(state() == "0 asked,  told, 0 shown", "and nothing is asked any more")
    }

    /// What could keep it silent when there is something to tell.
    func newsroomAgain() throws {
        let p = try home("news-again")
        try makeFolder(p.support)
        try Data().write(to: URL(fileURLWithPath: p.loginItem))
        var service: VersionService.Answer?
        var asked = 0
        var notes: [String] = []
        var panels = 0
        var front = false
        var allowed = false
        let room = Newsroom(p)
        room.ask = { answer in
            asked += 1
            let now = service
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { answer(now) }
        }
        // trouble with every new version
        room.askOthers = { version, answer in
            DispatchQueue.main.async { answer(Others(version: version, reports: [7], points: 2)) }
        }
        room.notify = { notes.append($0.id) }
        room.popUp = { panels += 1 }
        room.petitMacIsInFront = { front }
        room.canNotify = { allowed }
        func state(_ seconds: Double = 0.3) -> String {
            _ = wait(seconds) { false }
            defer {
                asked = 0
                notes = []
                panels = 0
            }
            return "\(asked) asked, \(notes.joined(separator: "+")) told, \(panels) shown"
        }
        room.again = 0.02
        room.look(ifOlderThan: Newsroom.pause)
        check(state(2.5) == "6 asked,  told, 0 shown", "without a network it tries again a few times, not for ever")
        service = ("1.1.0", nil)
        room.lookNow()
        check(
            state() == "1 asked,  told, 0 shown",
            "failed tries don't keep it from asking when Petit Mac comes to the front")
        allowed = true
        room.tell()
        check(
            state() == "0 asked, against 1.1.0 others told, 0 shown",
            "what macOS could not show is told as soon as you allow notifications")
        front = true
        room.lookNow()
        room.cutShort()
        room.lookNow()
        room.lookNow()
        check(
            state() == "0 asked,  told, 2 shown",
            "when the game starts before you have answered, the panel comes back afterwards")
        let build = package.info["PetitBoostLibraryBuild"] as? String ?? "?"
        func pause() throws { try build.write(toFile: p.support + "/paused", atomically: true, encoding: .utf8) }
        Newsroom.markRead(Report(p).unread, p)
        try pause()
        room.lookNow()
        check(state() == "0 asked,  told, 1 shown", "the fixes switched themselves off")
        Newsroom.markRead(Report(p).unread, p)
        Pause.end(p)
        room.lookNow()
        try pause()
        room.lookNow()
        check(state() == "0 asked,  told, 1 shown", "and when they do it again, that is told again")
        Newsroom.markRead(Report(p).unread, p)
        front = false
        chmod(p.support, 0o555)
        service = ("1.2.0", nil)
        room.look(ifOlderThan: 0)
        _ = wait(0.3) { false }
        room.look(ifOlderThan: 0)
        check(
            state() == "2 asked, against 1.2.0 others told, 0 shown",
            "when nothing can be saved, news is still told, and only once")
        chmod(p.support, 0o755)

        // The panel itself, only fully transparent and without focus.
        NSApplication.shared.setActivationPolicy(.prohibited)
        let menu = MenuBar(Model(p), unseen: true)
        var closed = 0
        menu.closed = { closed += 1 }
        // reaches only this program
        func changeSpace() {
            NSWorkspace.shared.notificationCenter.post(
                name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
        }
        menu.open(.news)
        changeSpace()
        check(menu.isOpen, "the news stays when macOS goes to the Space with Petit Mac's window")
        menu.close()
        menu.open(.main)
        menu.open(.news)
        check(menu.model.page == .main, "news does not replace a panel you are using")
        changeSpace()
        check(!menu.isOpen && wait(1) { closed == 2 }, "without news it closes, and the background part hears of it")

        room.look(ifOlderThan: 0)
        try files.removeItem(atPath: p.loginItem)
        try files.removeItem(atPath: p.support)
        _ = wait(0.3) { false }
        room.look(ifOlderThan: 0)
        check(
            state() == "1 asked,  told, 0 shown" && !files.fileExists(atPath: p.support),
            "after the removal it neither asks nor saves anything")
    }

    /// An answer from Petit Mac's page with reports of these versions.
    func reports(_ versions: [String]) -> Data {
        Data(
            ("["
                + versions.enumerated().map { i, v in
                    "{\"number\":\(i + 10),\"state\":\"open\",\"title\":\"Game \(v) crashes at the start\",\"body\":null,\"labels\":[{\"name\":\"bug\"}],\"user\":{\"id\":\(i)}}"
                }.joined(separator: ",") + "]").utf8)
    }

    func newsFromTheBackground() throws {
        let p = try home("news-background")
        try answer("1.1.0").write(to: URL(fileURLWithPath: p.home + "/stand-in-service"))
        try reports([]).write(to: URL(fileURLWithPath: p.home + "/stand-in-issues"))
        try install(p)
        func log() -> String { (try? String(contentsOfFile: p.log, encoding: .utf8)) ?? "" }
        check(
            wait(5) { log().contains("1.1.0 is the newest version") && Findings.load(p).others?.version == "1.1.0" }
                && !wait(0.5) { log().contains("told: ") }, "a new version is noticed, and nothing is told")
        let status = Report(p)
        check(
            status.isGood && status.text.contains("Version of the game: 1.0.0, newest 1.1.0")
                && status.text.contains("Nothing speaks against it so far."), "--status names it")
        let app = p.home + "/Applications/PetitMac.app/Contents/Info.plist"
        // you click Upgrade in Petit Mac, and then Play is there
        (["CFBundleShortVersionString": "0.2.6"] as NSDictionary).write(toFile: app, atomically: true)
        try petitMacReplaces(p, with: Data("another layer".utf8))
        check(
            wait(5) { Report(p).stories.map(\.id) == ["petit mac 0.2.6"] }
                && wait(5) { log().contains("told: Petit Mac is now 0.2.6") },
            "new graphics files in Petit Mac are told at once, before you click Play")
        (["CFBundleShortVersionString": "0.2.5"] as NSDictionary).write(toFile: app, atomically: true)
        try petitMacReplaces(p, with: SelfTest.original)
        check(wait(5) { isBoosted(p) } && Report(p).stories.isEmpty, "and it is over when Petit Mac brings known ones")
        let made = try MadeUp(p)
        let looks = { log().components(separatedBy: "looked at the ").count }
        check(
            wait(5) { looks() == 2 && Findings.load(p).files?.judgement.level == .fine },
            "a Wine that comes later is looked at, too")
        try MadeUp.program(offers: ["CreateFileW"], empty: ["Hollow", "CloseHandle"]).write(
            to: URL(fileURLWithPath: made.windows + "/kernel32.dll"))
        try "Wine 12".write(toFile: p.wine + "/version", atomically: true, encoding: .utf8)
        check(
            wait(5) { log().contains("told: Petit Planet 1.0.0 may crash") },
            "and another Wine that lacks something the game asks for is told before you click Play")
        try made.put()
        try "Wine 11".write(toFile: p.wine + "/version", atomically: true, encoding: .utf8)
        check(wait(5) { looks() == 4 && Report(p).stories.isEmpty }, "until it has it")
        // some hours later
        var old = Findings.load(p)
        old.others?.asked = Date().addingTimeInterval(-4 * 3600)
        old.save(p)
        try reports(["1.1.0"]).write(to: URL(fileURLWithPath: p.home + "/stand-in-issues"))
        try playedVersion(p, "1.1.0")
        check(
            wait(5) { log().contains("told: Trouble with Petit Planet 1.1.0?") },
            "trouble of other players with the installed version is told")
        check(
            files.fileExists(atPath: p.letter)
                && Report(p).text.contains("Warning: Trouble with Petit Planet 1.1.0? An open report of other players"),
            "with a report, and --status warns as well")

        // The library writes a file when the game starts. That is what wakes the background part, also when no window
        // ever comes.
        // now the file of the stand-in game is there, and the look at it is over
        end(try pretendGame(p))
        usleep(1_500_000)
        let build = package.info["PetitBoostLibraryBuild"] as? String ?? "?"
        func play(_ seconds: Int, _ code: Int32, _ lines: String) throws -> Bool {
            let count = Findings.load(p).sessions.count
            let pid = try pretend(
                p, "lib/wine/x86_64-unix/wine", named: #"C:\Test\PetitPlanet.exe"#, "\(seconds)", "\(code)")
            try Data().write(to: URL(fileURLWithPath: p.support + "/starting"))
            try "Petit Boost \(build)\nloaded, waiting for the first image\n\(lines)".write(
                toFile: p.gameLog, atomically: true, encoding: .utf8)
            waitpid(pid, nil, 0)
            started.removeAll { $0 == pid }
            unlink(p.support + "/starting")
            return wait(5) { Findings.load(p).sessions.count == count + 1 }
        }
        check(
            try play(3, 7, "") && Findings.load(p).sessions.last?.code == 7
                && Findings.load(p).sessions.last?.stage == .loaded,
            "a start that ends with an error is noticed by itself")
        check(wait(3) { log().contains("told: Petit Planet 1.1.0 showed no picture") }, "and told")
        let told = log().components(separatedBy: "told: ").count
        check(
            try play(3, 0, "the first image is made\ntexture reads: active\nfits: the game draws\n")
                && Findings.load(p).sessions.last?.stage == .draws, "so is one that goes well")
        check(
            !wait(1) { log().components(separatedBy: "told: ").count != told }
                && !Report(p).stories.contains { if case .failed = $0 { true } else { false } },
            "without a word, and it ends the warning")
        try Setup(p).remove()
        check(!files.fileExists(atPath: p.support), "and removing leaves nothing behind")
    }

    /// Petit Mac, as macOS tells other programs about it.
    final class Pretend: NSRunningApplication, @unchecked Sendable {
        override var bundleIdentifier: String? { Known.petitMacID }
    }
    final class Stranger: NSRunningApplication, @unchecked Sendable {  // an app that has nothing to do with any of this
        override var bundleIdentifier: String? { "com.example.other" }
        override var executableURL: URL? { URL(fileURLWithPath: "/Applications/Other.app/Contents/MacOS/Other") }
        override var activationPolicy: NSApplication.ActivationPolicy { .regular }
    }

    /// The background part inside this program, because only here we can tell it that Petit Mac was opened.
    func petitMacComes() throws {
        let p = try home("comes")
        let before = Log.file
        func newest(_ version: String) throws {
            try answer(version).write(to: URL(fileURLWithPath: p.home + "/stand-in-service"))
            var v = Versions.load(p)
            v.checked = nil
            v.save(p)
        }
        try makeFolder(p.support)
        try Data().write(to: URL(fileURLWithPath: p.loginItem))
        try newest("1.1.0")
        try reports(["1.1.0", "1.2.0"]).write(to: URL(fileURLWithPath: p.home + "/stand-in-issues"))
        Log.file = p.log
        defer { Log.file = before }
        func log() -> String { (try? String(contentsOfFile: p.log, encoding: .utf8)) ?? "" }
        // reaches only this program
        func tell(_ name: Notification.Name) {
            NSWorkspace.shared.notificationCenter.post(
                name: name, object: NSWorkspace.shared, userInfo: [NSWorkspace.applicationUserInfoKey: Pretend()])
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let agent = Agent(p, package, unseen: 1000)
        agent.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        guard let menu = agent.menu else {
            check(false, "it has a panel")
            return
        }
        let icon = Windows.One(number: 2, owner: 700, layer: 25, frame: NSRect(x: 1996, y: 1410, width: 32, height: 30))
        let its = Windows.One(
            number: 3, owner: 85118, layer: 101, frame: NSRect(x: 1997, y: 1240, width: 276, height: 168))
        var world = [icon]
        menu.isOneWindow = false
        menu.look = { _ in Windows(world) }
        menu.petitMac = { [85118] }
        menu.isGame = { _ in false }
        menu.pointer = { NSPoint(x: 2010, y: 1425) }
        menu.displays = {
            [(NSRect(x: 0, y: 0, width: 2560, height: 1440), NSRect(x: 0, y: 0, width: 2560, height: 1410))]
        }
        func news(_ seconds: Double) -> Bool { wait(seconds) { menu.isOpen && menu.model.page == .news } }
        check(
            wait(3) { log().contains("told: Trouble with Petit Planet 1.1.0?") } && !menu.isOpen,
            "without Petit Mac the panel stays closed")

        for file in ["open", "in-front"] {
            try Data().write(to: URL(fileURLWithPath: p.home + "/petit-mac-is-" + file))
        }
        tell(NSWorkspace.didLaunchApplicationNotification)
        check(news(4), "when Petit Mac is opened, the news opens")
        menu.close()
        tell(NSWorkspace.didLaunchApplicationNotification)
        check(news(4), "and each time again until you answer")
        unlink(p.home + "/petit-mac-is-in-front")
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared,
            userInfo: [NSWorkspace.applicationUserInfoKey: Stranger()])
        check(!menu.isOpen && !wait(1) { menu.isOpen }, "it goes when you go on to another app")
        try Data().write(to: URL(fileURLWithPath: p.home + "/petit-mac-is-in-front"))
        tell(NSWorkspace.didActivateApplicationNotification)
        check(news(2), "and comes back with Petit Mac")
        let game = try pretendGame(p)
        tell(NSWorkspace.didTerminateApplicationNotification)  // any event makes it look
        _ = wait(0.2) { false }
        try playedVersion(p, "1.0.0")  // Petit Mac writes its notes at the start, too
        check(wait(3) { !menu.isOpen }, "when the game starts, it goes")
        end(game)
        check(news(6), "and it comes back afterwards")
        menu.model.read()
        tell(NSWorkspace.didActivateApplicationNotification)
        check(!news(0.5), "after Got It it stays away")
        try newest("1.2.0")
        tell(NSWorkspace.didActivateApplicationNotification)
        check(news(2), "when Petit Mac comes to the front, it is asked again")

        menu.close()
        try newest("1.3.0")
        menu.clicked()
        world = [its, icon]
        check(wait(1) { menu.isOpen } && menu.model.page == .main, "a click on Petit Mac's icon opens the panel")
        check(wait(2) { log().contains("1.3.0 is the newest version") }, "and asks as well")
        menu.model.set(.news, on: false)
        try newest("1.4.0")
        menu.model.set(.news, on: true)
        check(wait(2) { log().contains("1.4.0 is the newest version") }, "so does turning the switch on")
        menu.close()
        _ = agent.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false)
        check(menu.isOpen, "opening the background part itself shows the panel too")
        for file in ["open", "in-front"] { unlink(p.home + "/petit-mac-is-" + file) }
        tell(NSWorkspace.didTerminateApplicationNotification)
        check(wait(2) { !menu.isOpen }, "when Petit Mac is closed, the panel goes")
        var gone = false
        DispatchQueue.global().async {
            try? agent.remove()
            DispatchQueue.main.async { gone = true }
        }
        check(wait(10) { gone } && !files.fileExists(atPath: p.support), "and it can be removed from within")
    }
}
