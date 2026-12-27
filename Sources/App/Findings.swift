import Foundation

/// Small notes that are kept in files. When one can't be saved, for example because the disk is full, it is kept in
/// memory, so that nothing is told twice.
enum Kept {
    private static var unsaved: [String: Data] = [:]

    static func load<T: Decodable>(_ type: T.Type, _ path: String) -> T? {
        (unsaved[path] ?? FileManager.default.contents(atPath: path)).flatMap {
            try? JSONDecoder().decode(type, from: $0)
        }
    }

    static func save(_ note: some Encodable, _ path: String, _ places: Places) {
        guard let data = try? JSONEncoder().encode(note) else { return }
        do {
            try makeFolder(places.support)
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            unsaved[path] = nil
        } catch {
            unsaved[path] = data
            Log.note("\((path as NSString).lastPathComponent): \(error.localizedDescription)")
        }
    }
}

/// What was found out about the installed version of the game, and about the one that is out. Kept in a file, so that
/// the panel can show it at once. Four things are looked at, and each can speak against a version:
/// the program files before the first start (Programs.swift), reports of other players (Others.swift), how the last
/// start went, and whether the game still uses the shaders that Petit Boost knows (both in Sessions.swift).
struct Findings: Codable, Equatable {
    struct Files: Codable, Equatable {
        var key: String  // of the files that were looked at
        var version: String?
        var looked = Date()
        var judgement = Judgement()
    }

    var files: Files?
    var unable: String?  // why the files could not be looked at
    var others: Others?
    var sessions: [Session] = []  // the last ten, the newest at the end
    var usualEnds: [Int32] = []  // with which codes the game ended after sessions that went well
    var fits: LibraryLog.Fits?

    static func load(_ places: Places) -> Findings { Kept.load(Findings.self, places.findings) ?? Findings() }
    func save(_ places: Places) { Kept.save(self, places.findings, places) }

    mutating func add(_ session: Session) {
        if session.isGood, let code = session.code, !usualEnds.contains(code) {
            usualEnds = (usualEnds + [code]).suffix(8)
        }
        sessions = (sessions + [session]).suffix(10)
    }

    /// This version ran well here, so nothing said before counts any more.
    func ranWell(_ version: String, files key: String? = nil) -> Bool {
        sessions.contains { $0.isGood && $0.version == version && (key == nil || $0.files == nil || $0.files == key) }
    }

    // MARK: what it means

    /// What speaks against the installed version, or against `newest` before it is installed.
    func stories(installed: String, newest: String, petitMac: String?, app: String?, library: String?) -> [Story] {
        var list: [Story] = []
        if let (session, failure) = Session.failure(sessions, usual: usualEnds), session.version == installed,
            session.petitMac == petitMac, session.app == app
        {
            list.append(.failed(session, failure))
        }
        var level = Judgement.Level.fine
        var reasons: [String] = []
        if let files, files.version == installed, !ranWell(installed, files: files.key) {
            level = files.judgement.level
            reasons = files.judgement.reasons
        }
        let about = level == .fine ? newest : installed
        let counts = others?.version == about && !ranWell(about)
        if counts, let others, others.isTrouble {
            reasons.append(
                "\(others.bad < 2 ? "An open report" : "\(others.bad) open reports") of other players at Petit Mac's page speak\(others.bad < 2 ? "s" : "") of trouble with it."
            )
        }
        if !reasons.isEmpty { list.append(.against(about, level, reasons, isInstalled: about == installed)) }
        if counts, let release = others?.release, petitMac.map({ Versions.isNewer(release, than: $0) }) ?? true {
            list.append(.petitMacFirst(release, about))
        }
        if let fits, fits.isBad, fits.library == library { list.append(.slower(fits)) }
        if let last = sessions.last, let idle = last.idle, !idle.isEmpty, last.petitMac == petitMac, last.app == app {
            list.append(.idle(idle.compactMap(Fix.init(rawValue:)), "\(petitMac ?? "") \(app ?? "")"))
        }
        return list
    }

    /// One line for a version that nothing speaks against.
    func quietLine(installed: String, newest: String) -> String? {
        if newest != installed {
            var line = "\(newest) is out, you have \(installed)."
            if let others, others.version == newest, others.isRead {
                line +=
                    others.reports.isEmpty
                    ? " Nothing speaks against it so far." : " \(count(others)) it, which can be anything."
            }
            return line
        }
        guard
            Versions.isNewer(installed, than: Known.gameVersion)
                || files?.version == installed && files?.judgement.notes.isEmpty == false
        else { return nil }
        if ranWell(installed, files: files?.key) {
            guard let fits, fits.version == installed else { return "\(installed) runs." }
            return "\(installed) runs, "
                + (fits.isLow ? "but fewer speedups than usual were in use the last time." : "and the speedups fit it.")
        }
        guard let files, files.version == installed else {
            return "\(installed) is installed. " + (unable ?? "Not checked yet.")
        }
        var line = "\(installed) is installed, nothing speaks against it."
        if let remark = files.judgement.remark { line += " " + remark }
        if let others, others.version == installed, !others.reports.isEmpty {
            line += " \(count(others)) it, which can be anything."
        }
        return line
    }

    private func count(_ others: Others) -> String {
        others.reports.count == 1 ? "One open report names" : "\(others.reports.count) open reports name"
    }
}

/// What the game library found out on a chip that is new to Petit Boost: is each faster part really faster there?
/// Sources/GameLibrary/trials.h explains it and writes the file. On an M5 there is none.
struct Trials {
    static let parts = [
        "swaps": "single shaders", "groups": "compute jobs", "corner": "corner shading", "mirror": "reflections",
        "water": "water", "clouds": "clouds",
    ]
    /// "Apple M1 Pro, 25D125, <build of the library>": the results hold for exactly this.
    let chip: String
    var lines: [String] = []

    init?(_ places: Places) {
        guard let data = FileManager.default.contents(atPath: places.trials), data.count < 4096 else { return nil }
        let text = String(decoding: data, as: UTF8.self).split(separator: "\n")
        guard let chip = text.first(where: { $0.hasPrefix("chip ") }) else { return nil }
        self.chip = Letter.plain(String(chip.dropFirst(5)))
        for line in text {
            let words = line.split(separator: " ")
            let numbers = words.dropFirst().compactMap { Int($0) }
            // trials, time per frame with it and without it (in 1/1000 ms), when
            guard words.count == 5, numbers.count == 4, let name = Trials.parts[String(words[0])],
                (1...3).contains(numbers[0]), (1..<1_000_000).contains(numbers[1]),
                (1..<1_000_000).contains(numbers[2])
            else { continue }
            let with = Double(numbers[1]) / 1000
            let without = Double(numbers[2]) / 1000
            lines.append(
                "\(name): \(Trials.ms(with)) ms per frame with it, \(Trials.ms(without)) without, "
                    + (numbers[0] < 3
                        ? "not clear yet, on"
                        : with > without
                            ? "slower on this chip, so it is off on purpose"
                            : "\(Trials.ms(without - with)) ms faster, on"))
        }
    }

    private static func ms(_ x: Double) -> String { String(format: "%.1f", locale: nil, x) }
}

/// The text for an issue. It holds versions, names of the game's files, numbers and times, but nothing about you or
/// your account.
enum Letter {
    static func text(_ report: Report, _ places: Places) -> String {
        let f = report.findings
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.dateFormat = "yyyy-MM-dd HH:mm"
        var lines = ["Petit Boost found something about Petit Planet, please look into it.", "", "What it says:"]
        lines += report.stories.isEmpty ? ["- nothing at the moment"] : report.stories.map { "- \($0.words)" }

        let os = ProcessInfo.processInfo.operatingSystemVersion
        let wine = version(places.wine + "/version")
        let dxmt = version(places.layerVersion)
        lines += [
            "", "Versions:",
            "- game \(report.installed ?? "not installed"), build \(report.build ?? "unknown"); newest \(report.versions.newest ?? "unknown"), announced \(report.versions.announced ?? "none"); this Petit Boost was made for \(Known.gameVersion)",
            "- Petit Boost \(Package.current?.version ?? "?") (\(report.app ?? "?")), fixes \(report.layer), \(report.paused ? "paused" : "not paused"), switched off: \(Fix.shown.filter { report.on[$0] != true && !$0.startsOff }.map(\.rawValue).joined(separator: " ").ifEmpty("none"))",
            "- Petit Mac \(report.petitMac ?? "not found"), Wine \(wine), DXMT \(dxmt), macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
        ]

        lines += ["", "This Mac:"] + thisMac(report, places)

        lines += [
            "",
            "Program files (names, and what Petit Mac's Wine doesn't have; \"empty\" functions are there by name only, \"later\" ones are looked for when they are used):",
        ]
        if let files = f.files {
            lines.append(
                "- looked at \(clock.string(from: files.looked)), game \(files.version ?? "unknown"), result: \(["nothing speaks against it", "may crash", "may not start"][files.judgement.level.rawValue])"
            )
            lines +=
                files.judgement.notes.isEmpty
                ? ["- all as in \(Known.gameVersion)"]
                : files.judgement.notes.map {
                    "- " + ($0.count > 400 ? $0.prefix(400) + "... (all of them: Petit Boost --programs)" : $0)
                }
        }
        if let unable = f.unable { lines.append("- \(unable)") }

        lines += ["", "Reports of other players:"]
        if let others = f.others {
            lines.append(
                "- asked \(clock.string(from: others.asked)) about \(others.version): "
                    + (!others.isRead
                        ? "GitHub gave no usable answer"
                        : others.reports.isEmpty
                            ? "no open report names it"
                            : "open reports " + others.reports.prefix(20).map { "#\($0)" }.joined(separator: " ")
                                + ", weight \(others.points)")
                    + (others.release.map { "; Petit Mac \($0) was made for it" } ?? ""))
            lines.append("- they are at github.com/SailorSnoW/petit-mac/issues")
        } else {
            lines.append(
                "- \(Versions.isNewer(report.versions.newest ?? "0", than: Known.gameVersion) || Versions.isNewer(report.installed ?? "0", than: Known.gameVersion) ? "no answer from GitHub yet" : "not asked, because there is no version that Petit Boost doesn't know")"
            )
        }

        lines += ["", "The last starts:"]
        lines +=
            f.sessions.isEmpty
            ? ["- none seen"]
            : f.sessions.suffix(6).map { s in
                "- \(clock.string(from: s.started)), game \(s.version ?? "?") \(s.build ?? ""), \(Letter.length(s.seconds)), \(s.end), "
                    + [
                        "nothing known about its picture", "the library was loaded, no image",
                        "first image, nothing drawn", "it drew",
                    ][s.stage.rawValue]
                    + (s.complaint ? ", the protection wrote driverError.log into the game's folder" : "")
            }
        if let fits = f.fits {
            lines.append(
                "- shaders: \(fits.seen) of \(fits.usual) usual ones, \(fits.made) in all, \(fits.minutes) minutes after the world was loaded, written \(clock.string(from: fits.written)) by library \(fits.library)"
                    + (fits.isLow ? fits.again ? ", low for the second time in a row" : ", low for the first time" : "")
                    + (fits.without.isEmpty ? "" : "; missing: \(fits.without)"))
        }
        let log = loglines(places)
        if !log.isEmpty {
            lines +=
                [
                    "",
                    "From the library's log (~/Library/Logs/PetitBoost.txt, last written \(LibraryLog(places).map { clock.string(from: $0.written) } ?? "at an unknown time")):",
                ] + log.map { "  " + $0 }
        }
        lines += [
            "",
            "More: ~/Library/Logs/PetitBoost.log (the app), Docs/development.md (how to renew the lists after an update).",
        ]
        return clean(lines.joined(separator: "\n"), places) + "\n"
    }

    /// What somebody has to know who has another Mac: everything was measured on an M5 Max.
    private static func thisMac(_ report: Report, _ places: Places) -> [String] {
        var lines = [
            "- \(system("machdep.cpu.brand_string")), \(ProcessInfo.processInfo.physicalMemory >> 30) GB of memory, macOS build \(system("kern.osversion"))",
            "- on: \(Fix.shown.filter { report.on[$0] == true }.map(\.rawValue).joined(separator: " ").ifEmpty("nothing"))",
        ]
        let shown = Set(Fix.allCases.map(\.file))
        let hidden = ((try? FileManager.default.contentsOfDirectory(atPath: places.support)) ?? []).filter {
            ($0.hasPrefix("off-") || $0.hasPrefix("on-")) && !shown.contains($0)
        }
        if !hidden.isEmpty {
            lines.append("- hidden switches: " + hidden.sorted().prefix(20).map(plain).joined(separator: " "))
        }
        if let trials = Trials(places) {
            // the library doesn't use what an earlier macOS or an earlier version of itself has found out
            let isOld = !trials.chip.hasSuffix(", \(system("kern.osversion")), \(report.library ?? "?")")
            lines.append(
                "- tried out in the game, for \(trials.chip)\(isOld ? ", which is not used any more" : ""):\(trials.lines.isEmpty ? " no results" : "")"
            )
            lines += trials.lines.map { "  - " + $0 }
        } else {
            lines.append("- tried out in the game: nothing (only on chips other than the M5, during heavy play)")
        }
        return lines
    }

    private static func system(_ name: String) -> String {
        var text = [CChar](repeating: 0, count: 100)
        var size = text.count
        guard sysctlbyname(name, &text, &size, nil, 0) == 0 else { return "unknown" }
        return plain(String(cString: text))
    }

    /// One line of ordinary characters.
    static func plain(_ text: String) -> String {
        String(
            text.unicodeScalars.prefix(160).map {
                (32...126).contains($0.value) && !"|`".unicodeScalars.contains($0) ? Character($0) : "?"
            })
    }

    /// The first lines, and those that say that something was given up.
    private static func loglines(_ places: Places) -> [String] {
        guard let data = FileManager.default.contents(atPath: places.gameLog), data.count < 64 << 20 else { return [] }
        let all = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
        let odd = all.dropFirst().filter { line in
            line.hasPrefix("fits: ") || line.hasPrefix("trial: ")
                || [
                    "paused", "fail", "not used", "gave up", "not known", "does not", "error", "is off",
                    "doing nothing", "does nothing", "could not", "not as expected", "draw from now on",
                    "draws from now on", "the first image is made", "on this chip", " test passed, ",
                ].contains(where: line.contains)
        }
        return ((all.first.map { [$0] } ?? []) + odd.prefix(25)).map { String($0.prefix(300)) }
    }

    static func length(_ seconds: Double) -> String {
        let seconds = Int(min(max(seconds, 0), 1e7).rounded())
        return seconds < 100 ? "\(seconds) seconds" : "\((seconds + 30) / 60) minutes"
    }

    private static func version(_ path: String) -> String {
        FileManager.default.contents(atPath: path).map {
            String(decoding: $0.prefix(80), as: UTF8.self).split(separator: "\n").first.map {
                $0.split(separator: " ").map { Programs.printable(String($0)) }.joined(separator: " ")
            } ?? "?"
        } ?? "not there"
    }

    /// Your home folder and your name in it are nobody's business.
    static func clean(_ text: String, _ places: Places) -> String {
        var text = text
        for home in Set([places.home, realPath(places.home) ?? places.home]) where home.count > 1 {
            text = text.replacingOccurrences(of: home, with: "~").replacingOccurrences(
                of: home.replacingOccurrences(of: "/", with: "\\"), with: "~")
        }
        return text.replacingOccurrences(
            of: #"[/\\]+Users[/\\]+[^/\\\s"',;:]+"#, with: "~", options: [.regularExpression, .caseInsensitive])
    }

    /// Saved next to our other files, so that it is there even if nobody copied it.
    static func write(_ report: Report, _ places: Places) -> String {
        let text = text(report, places)
        do {
            try makeFolder(places.support)
            try Data(text.utf8).write(to: URL(fileURLWithPath: places.letter), options: .atomic)
        } catch { Log.note("report: \(error.localizedDescription)") }
        return text
    }
}

extension String { fileprivate func ifEmpty(_ other: String) -> String { isEmpty ? other : self } }
