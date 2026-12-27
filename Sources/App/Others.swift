import Foundation

/// Do other players have trouble with a new version of the game? Petit Mac's developer collects reports on a public
/// page at GitHub, and lists there what each new Petit Mac brings. That page is asked only while there is a version
/// that this Petit Boost doesn't know and that hasn't run well here, and then every three hours at the most. The
/// question holds nothing about you, this Mac or the version. Anybody can write there, so the texts are only used for
/// counting: they are never shown, saved or put into the report.
struct Others: Codable, Equatable {
    var version: String  // the version of the game this is about
    var asked = Date()
    var reports: [Int] = []  // the numbers of open reports that name it
    var bad = 0  // so many of them speak of trouble
    var points = 0  // how much they weigh
    var release: String?  // a newer Petit Mac that was made for it
    // false: GitHub answered with something else, for example because this network has asked too often
    var isRead = true

    /// One report alone can be anything. Two people with trouble, or one who says so in the title, are worth a word.
    var isTrouble: Bool { points >= 2 }

    static let page = "https://api.github.com/repos/SailorSnoW/petit-mac/"
    static let questions = ["issues?state=open&per_page=50&sort=created", "releases?per_page=5"]
    static let period = 3 * 3600.0

    /// Answers on the main thread; nil when GitHub could not be reached.
    static func ask(_ places: Places, about version: String, _ answer: @escaping (Others?) -> Void) {
        let petitMac = PetitMac.find(places).map(PetitMac.version)
        if places.practice {  // a stand-in home never uses the network
            let data = ["stand-in-issues", "stand-in-releases"].map {
                FileManager.default.contents(atPath: places.home + "/" + $0)
            }
            let now = data[0].map {
                read(issues: $0, releases: data[1] ?? Data("[]".utf8), about: version, petitMac: petitMac)
                    ?? Others(version: version, isRead: false)
            }
            DispatchQueue.main.async { answer(now) }
            return
        }
        DispatchQueue.global(qos: .utility).async {
            VersionService.isFarAway(URL(string: page)!)
                ? go(about: version, petitMac, answer) : DispatchQueue.main.async { answer(nil) }
        }
    }

    private static func go(about version: String, _ petitMac: String?, _ answer: @escaping (Others?) -> Void) {
        let session = VersionService.session()
        let group = DispatchGroup()
        let lock = NSLock()
        var found: [Int: Data] = [:]
        var isReached = false
        for (i, question) in questions.enumerated() {
            group.enter()
            session.dataTask(with: URL(string: page + question)!) { data, response, _ in
                lock.withLock {
                    if response != nil { isReached = true }
                    if (response as? HTTPURLResponse)?.statusCode == 200, let data, data.count < 8 << 20 {
                        found[i] = data
                    }
                }
                group.leave()
            }.resume()
        }
        session.finishTasksAndInvalidate()
        group.notify(queue: .global(qos: .utility)) {
            let now =
                found.count == questions.count
                ? read(issues: found[0]!, releases: found[1]!, about: version, petitMac: petitMac) : nil
            DispatchQueue.main.async { answer(now ?? (isReached ? Others(version: version, isRead: false) : nil)) }
        }
    }

    // MARK: weighing the answers

    /// Words in a title that speak of a game that doesn't start or run, and those that speak of any trouble.
    private static let grave = [
        "crash", "start", "launch", "black screen", "white screen", "stuck", "freez", "hang", "exit", "closes", "quits",
        "闪退", "崩溃", "黑屏", "白屏", "打不开", "进不去", "启动",
    ]
    // in what a new Petit Mac brings
    private static let helps = ["fix", "crash", "support", "compat", "requir", "launch", "start", "修复", "支持", "兼容"]
    private static let any = [
        "error", "fail", "broke", "break", "not work", "not open", "not load", "not run", "doesn't", "does not",
        "doesn’t", "can't", "can’t", "cannot", "won't", "won’t", "unable", "报错", "无法", "不能",
    ]

    /// "launcher" doesn't speak of a launch, and "change" doesn't speak of a hang.
    private static func speaks(_ text: String, of words: [String]) -> Bool {
        let text = text.lowercased().replacingOccurrences(of: "launcher", with: " ").replacingOccurrences(
            of: "chang", with: " ")
        return words.contains(where: text.contains)
    }

    static func read(issues: Data, releases: Data, about version: String, petitMac: String?) -> Others? {
        guard let issues = try? JSONSerialization.jsonObject(with: issues) as? [[String: Any]],
            let releases = try? JSONSerialization.jsonObject(with: releases) as? [[String: Any]]
        else { return nil }
        var out = Others(version: version)
        var people: [Int: Int] = [:]
        var isShared = false
        for issue in issues.prefix(100) {
            guard issue["pull_request"] == nil, issue["state"] as? String == "open",
                let number = issue["number"] as? Int, let title = issue["title"] as? String
            else { continue }
            let labels = (issue["labels"] as? [[String: Any]] ?? []).compactMap {
                ($0["name"] as? String)?.lowercased()
            }
            // not a wish or a question
            guard labels.isEmpty || labels.contains(where: { $0.contains("bug") || $0.contains("crash") }) else {
                continue
            }
            let inTitle = names(version, in: title)
            let isGrave = speaks(title, of: grave)
            guard inTitle || names(version, in: issue["body"] as? String ?? "") else { continue }
            out.reports.append(number)
            // Everybody who fills in the form names the version, also for a small flaw. So a report counts by what its
            // title says.
            let isQuestion = title.contains("?") || title.contains("？")
            let isBad = isGrave || speaks(title, of: any)
            let weight = !inTitle ? isGrave ? 1 : 0 : !isBad ? 0 : isQuestion ? 1 : 2
            if weight > 0 { out.bad += 1 }
            let author = (issue["user"] as? [String: Any])?["id"] as? Int ?? -number
            people[author] = max(people[author] ?? 0, weight)
            if weight > 0, (issue["reactions"] as? [String: Any])?["+1"] as? Int ?? 0 >= 2 { isShared = true }
        }
        out.points = people.values.reduce(0, +) + (isShared ? 1 : 0)
        if let petitMac {
            let newer = releases.prefix(10).compactMap { r -> String? in
                guard r["draft"] as? Bool != true, r["prerelease"] as? Bool != true,
                    let tag = (r["tag_name"] as? String).flatMap(Versions.clean)
                else { return nil }
                let number = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                guard number.allSatisfy({ $0.isNumber || $0 == "." }), Versions.isNewer(number, than: petitMac) else {
                    return nil
                }
                let lines = ((r["name"] as? String ?? "") + "\n" + (r["body"] as? String ?? "")).prefix(50_000).split(
                    separator: "\n")
                // "tested with 1.1.0" needs no update
                return lines.contains { line in speaks(String(line), of: helps) && names(version, in: String(line)) }
                    ? number : nil
            }
            out.release = newer.max { Versions.isNewer($1, than: $0) }
        }
        return out
    }

    /// Does this text name that version of the game? "Petit Planet 1.1.0" and "version 1.1" do, "macOS 1.1.0" and
    /// "1.1.0.2" don't.
    static func names(_ version: String, in text: String) -> Bool {
        guard version.contains("."), version.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) else {
            return false
        }
        let short = version.hasSuffix(".0") ? String(version.dropLast(2)) : version
        // Runs of letters and runs of digits with dots; everything else only separates them. Other scripts have no
        // spaces, so each of their signs is a word.
        var words: [String] = []
        var isNumber = false
        var isOpen = false
        for c in text.lowercased().unicodeScalars.prefix(100_000) {
            let digit = ("0"..."9").contains(c) || c == "."
            let letter = ("a"..."z").contains(c)
            if digit || letter {
                if isOpen, isNumber == digit {
                    words[words.count - 1].unicodeScalars.append(c)
                } else {
                    words.append(String(c))
                }
                isNumber = digit
                isOpen = true
            } else {
                isOpen = false
                if c.value > 0x2e80 || ",;!?".unicodeScalars.contains(c) { words.append(String(c)) }
            }
        }
        let fillers: Set = [
            "v", "ver", "version", "versions", "release", "is", "to", "the", "on", "at", "or", "with", "update",
            "updated", "patch",
        ]
        let foreign: Set = [
            "macos", "mac", "petitmac", "os", "osx", "dxmt", "wine", "rosetta", "moltenvk", "vulkan", "metal",
            "launcher", "commit", "hud", "driver", "gb", "boost",
        ]
        let own: Set = ["v", "ver", "version", "game", "planet", "patch", "update", "本", "新"]
        for (i, word) in words.enumerated() {
            let number = word.trimmingCharacters(in: ["."])
            guard number == version || number == short else { continue }
            let before = words[max(0, i - 5)..<i].reversed().prefix { ![",", ";", "!", "?"].contains($0) }
            if let about = before.first(where: { !fillers.contains($0) }), foreign.contains(about) { continue }
            if number.filter({ $0 == "." }).count > 1 { return true }
            if let last = before.first, own.contains(last) { return true }  // "1.1" alone could be anything
        }
        return false
    }
}
