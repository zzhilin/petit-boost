import CryptoKit
import Foundation

/// Does Petit Mac's Wine have everything the game's program files ask for? Every Windows program names, in lists near
/// its start, the files and functions it needs. Only these lists are read, so a look at all files takes a fraction of a
/// second. It is taken after an update was installed and before its first start. It can't prove that the new version
/// runs, but it finds what would certainly be missing.

/// The lists of one Windows program: what it needs and what it offers to others. Such files come from outside and can
/// be damaged, so every number in them is checked, and there is a limit to how much is read.
final class ProgramFile {
    struct Strange: Error {}
    typealias Need = (file: String, functions: [String], late: Bool)  // late: looked for only when it is used

    private let piece: (Int64) -> [UInt8]  // reads one piece of 64 KB, nothing behind the end
    private var blocks: [Int64: [UInt8]] = [:]  // what was read so far, in pieces of 64 KB
    // of all names so far: a damaged list can name the same long one again and again
    private var letters = 0
    private var lists: [(at: Int64, size: Int64)] = []
    private(set) var parts: [(name: String, at: Int64, room: Int64, from: Int64, size: Int64)] = []
    private(set) var made: Int64 = 0, size: Int64 = 0  // when it was built, and its size in memory

    private init(_ piece: @escaping (Int64) -> [UInt8]) { self.piece = piece }

    static func reading<T>(_ path: String, _ body: (ProgramFile) throws -> T) throws -> T {
        guard let f = openFile(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC) else { throw Strange() }
        defer { close(f) }
        var s = stat()
        // the last one: only in iCloud
        guard fstat(f, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_flags & UInt32(SF_DATALESS) == 0 else {
            throw Strange()
        }
        let file = ProgramFile { i in
            var b = [UInt8](repeating: 0, count: 1 << 16)
            var n = 0
            repeat { n = pread(f, &b, b.count, off_t(i << 16)) } while n < 0 && errno == EINTR
            b.removeLast(b.count - max(n, 0))
            return b
        }
        try file.start()
        return try body(file)
    }

    /// The same for a program that is only in memory. The tests damage one in thousands of ways, without writing
    /// thousands of files.
    static func reading<T>(_ data: [UInt8], _ body: (ProgramFile) throws -> T) throws -> T {
        let file = ProgramFile { i in
            i < data.count >> 16 + 1
                ? Array(data[min(Int(i) << 16, data.count)..<min((Int(i) + 1) << 16, data.count)]) : []
        }
        try file.start()
        return try body(file)
    }

    private func start() throws {
        guard try number(0, 2) == 0x5a4d else { throw Strange() }
        let head = try number(0x3c)
        // a program for 64-bit Windows
        guard try number(head) == 0x4550, try number(head + 4, 2) == 0x8664, try number(head + 24, 2) == 0x20b else {
            throw Strange()
        }
        let count = try number(head + 6, 2)
        let rest = head + 24
        let tables = try number(rest + 108)
        made = try number(head + 8)
        size = try number(rest + 56)
        guard count <= 96, tables <= 16 else { throw Strange() }
        lists = try (0..<16).map {
            $0 < tables ? (try number(rest + 112 + 8 * $0), try number(rest + 116 + 8 * $0)) : (0, 0)
        }
        let first = try rest + number(head + 20, 2)
        parts = try (0..<count).map { i in
            let at = first + 40 * i
            let name = String(decoding: try bytes(at, 8).prefix { $0 != 0 }, as: UTF8.self)
            return (
                name, try number(at + 12), max(try number(at + 8), try number(at + 16)), try number(at + 20),
                try number(at + 16)
            )
        }
    }

    // MARK: reading

    private func block(_ i: Int64) throws -> [UInt8] {
        if let b = blocks[i] { return b }
        guard i >= 0, blocks.count < 512 else { throw Strange() }
        let b = piece(i)
        guard !b.isEmpty else { throw Strange() }
        blocks[i] = b
        return b
    }

    func bytes(_ at: Int64, _ count: Int) throws -> [UInt8] {
        guard at >= 0, at < 1 << 40, (0...(1 << 22)).contains(count) else { throw Strange() }
        var out: [UInt8] = []
        var at = at
        while out.count < count {
            let b = try block(at >> 16)
            let from = Int(at & 0xffff)
            let n = min(count - out.count, b.count - from)
            guard n > 0 else { throw Strange() }
            out += b[from..<(from + n)]
            at += Int64(n)
        }
        return out
    }

    func number(_ at: Int64, _ size: Int = 4) throws -> Int64 {
        guard at >= 0 else { throw Strange() }
        var out: Int64 = 0
        for i in 0..<Int64(size) {
            let b = try block((at + i) >> 16)
            let k = Int((at + i) & 0xffff)
            guard k < b.count else { throw Strange() }
            out |= Int64(b[k]) << (8 * i)
        }
        return out
    }

    func text(_ at: Int64) throws -> String {
        var out: [UInt8] = []
        var at = at
        while true {
            let b = try block(at >> 16)
            let from = Int(at & 0xffff)
            guard at >= 0, from < b.count, out.count < 4096 else { throw Strange() }
            if let end = b[from...].firstIndex(of: 0) {
                out += b[from..<end]
                break
            }
            out += b[from...]
            at += Int64(b.count - from)
        }
        letters += out.count
        guard out.count < 4096, letters < 32 << 20 else { throw Strange() }
        return String(decoding: out, as: UTF8.self)
    }

    /// Where something stands in the file that has this place in memory.
    private func place(_ at: Int64) throws -> Int64 {
        for p in parts where at >= p.at && at < p.at + p.room {
            guard at - p.at < p.size else { throw Strange() }
            return at - p.at + p.from
        }
        throw Strange()
    }

    // MARK: the lists

    func needs() throws -> [Need] {
        var found: [Need] = []
        var total = 0
        for (which, step, name, late) in [(1, 20, 12, false), (13, 32, 4, true)] as [(Int, Int64, Int64, Bool)]
        where lists[which].at != 0 {
            var at = try place(lists[which].at)
            while true {
                let file = try number(at + name)
                if file == 0 { break }
                var table = try number(at + (late ? 16 : 0))
                if table == 0, !late { table = try number(at + 16) }
                let functions = table == 0 ? [] : try functions(table)
                total += functions.count + 1
                guard total < 200_000 else { throw Strange() }
                found.append((try text(place(file)).lowercased(), functions, late))
                at += step
            }
        }
        return found
    }

    private func functions(_ table: Int64) throws -> [String] {
        var out: [String] = []
        var at = try place(table)
        while true {
            let low = try number(at)
            let high = try number(at + 4)
            if low == 0, high == 0 { return out }
            guard out.count < 100_000 else { throw Strange() }
            out.append(high >> 31 == 1 ? "#\(low & 0xffff)" : try text(place(low & 0x7fff_ffff) + 2))
            at += 8
        }
    }

    /// Every function it offers, and where that is.
    func offers() throws -> [String: Int64] {
        guard lists[0].at != 0 else { return [:] }
        let at = try place(lists[0].at)
        let base = try number(at + 16)
        let count = try number(at + 20)
        let names = try number(at + 24)
        guard count <= 1 << 16, names <= 1 << 16 else { throw Strange() }
        if count == 0 { return [:] }
        let where_ = try place(number(at + 28))
        let places = try (0..<count).map { try number(where_ + 4 * $0) }
        var out: [String: Int64] = [:]
        for (i, p) in places.enumerated() where p != 0 { out["#\(base + Int64(i))"] = p }
        guard names > 0 else { return out }
        let texts = try place(number(at + 32))
        let numbers = try place(number(at + 36))
        for i in 0..<names {
            let k = try number(numbers + 2 * i, 2)
            guard k < count else { throw Strange() }
            out[try text(place(number(texts + 4 * i)))] = places[Int(k)]
        }
        return out
    }

    /// Wine knows many functions only by name: whoever calls one of them is ended. Their code is always the same and
    /// points to that name.
    func isEmpty(_ name: String, at: Int64) -> Bool {
        if at >= lists[0].at, at < lists[0].at + lists[0].size { return false }  // passed on to another file
        guard let start = try? place(at), let code = try? bytes(start, 32), code.starts(with: [0x48, 0x83, 0xec]),
            let i = (0...16).first(where: { Array(code[$0..<($0 + 3)]) == [0x48, 0x8d, 0x15] })
        else { return false }
        let far = Int64(
            Int32(
                bitPattern: UInt32(
                    truncatingIfNeeded: code[(i + 3)..<(i + 7)].reversed().reduce(0 as Int64) { $0 << 8 | Int64($1) })))
        return (try? text(place(at + Int64(i) + 7 + far))) == name
    }

    /// The version its maker wrote into it, like 2022.3.62.1.
    func version() -> String? {
        guard lists[2].at != 0, let base = try? place(lists[2].at) else { return nil }
        /// One level of a tree of folders: the first entry, or the one with this number.
        func entry(_ folder: Int64, _ wanted: Int64?) throws -> Int64 {
            let count = try number(folder + 12, 2) + number(folder + 14, 2)
            for i in 0..<min(count, 4096) where try wanted == nil || number(folder + 16 + 8 * i) == wanted {
                return try number(folder + 20 + 8 * i)
            }
            throw Strange()
        }
        let folder: Int64 = 0x8000_0000
        guard let kind = try? entry(base, 16), kind & folder != 0, let name = try? entry(base + kind & ~folder, nil),
            name & folder != 0,
            let leaf = try? entry(base + name & ~folder, nil), leaf & folder == 0,
            let at = try? place(number(base + leaf)), let b = try? bytes(at, 92)
        else { return nil }
        guard
            let i = stride(from: 32, to: 60, by: 4).first(where: {
                Array(b[$0..<($0 + 4)]) == [0xbd, 0x04, 0xef, 0xfe]
            })
        else { return nil }
        func half(_ k: Int) -> Int { Int(b[i + k]) | Int(b[i + k + 1]) << 8 }
        return "\(half(10)).\(half(8)).\(half(14)).\(half(12))"
    }

    /// Windows has file names that stand for a group of functions, like api-ms-win-core-file-l1-2-0.dll. Which file is
    /// really meant says a table in apisetschema.dll. Names count without their last number.
    static func groups(_ path: String) throws -> [String: String] { try reading(path) { try $0.groups() } }

    func groups() throws -> [String: String] {
        guard let part = parts.first(where: { $0.name == ".apiset" }) else { throw Strange() }
        let b = try bytes(part.from, Int(min(part.size, 1 << 22)))
        func n(_ at: Int) throws -> Int {
            guard at >= 0, at + 4 <= b.count else { throw Strange() }
            return Int(b[at]) | Int(b[at + 1]) << 8 | Int(b[at + 2]) << 16 | Int(b[at + 3]) << 24
        }
        func words(_ at: Int, _ size: Int) throws -> String {
            guard at >= 0, size >= 0, size < 2048, at + size <= b.count else { throw Strange() }
            return String(
                decoding: stride(from: at, to: at + size - 1, by: 2).map { UInt16(b[$0]) | UInt16(b[$0 + 1]) << 8 },
                as: UTF16.self
            ).lowercased()
        }
        guard try n(0) == 6, try n(12) <= 1 << 16 else { throw Strange() }  // the only kind there is since Windows 10
        var out: [String: String] = [:]
        for i in 0..<(try n(12)) {
            let at = try n(16) + 24 * i
            var host = ""
            for k in 0..<min(try n(at + 20), 64) {
                let value = try n(at + 16) + 20 * k
                if try n(value + 8) == 0 { host = try words(n(value + 12), n(value + 16)) }  // the one for everybody
            }
            out[try words(n(at + 4), n(at + 12))] = host
        }
        return out
    }
}

/// One of the game's program files, as it was found.
struct Program: Codable, Equatable {
    /// Something it asks for that isn't there.
    struct Gap: Codable, Hashable {
        var file: String
        var function: String?  // nil: the whole file is missing
        var empty = false  // Wine has the function by name only
        var late = false  // looked for only when it is used

        var words: String {
            (late ? "later " : "") + file + (function.map { "!\($0)" } ?? "") + (empty ? " (empty)" : "")
        }
    }

    var name: String  // with "Plugins/" in front if it is one of those
    var made: Int64 = 0, size: Int64 = 0
    var version: String?
    var gaps: [Gap] = []
    var isRead = true  // false: not a program for 64-bit Windows, or damaged

    var isPlugin: Bool { name.hasPrefix("Plugins/") }
    var isDriver: Bool { name.lowercased().hasSuffix(".sys") }
    /// The game does without these: they report crashes, or belong to graphics cards that no Mac has.
    var isExtra: Bool {
        ["unitycrashhandler", "gfsdk_aftermath", "nvngx", "apm4webcrash", "crashreport"].contains {
            (name.lowercased().split(separator: "/").last ?? "").hasPrefix($0)
        }
    }

    /// One line, from which `init(line:)` makes the same again.
    var line: String {
        ([name, isRead ? "\(String(made, radix: 16)) \(String(size, radix: 16)) \(version ?? "-")" : "not read"]
            + (gaps.isEmpty ? [] : [gaps.map(\.words).joined(separator: ", ")])).joined(separator: " | ")
    }

    init(name: String) { self.name = name }

    init?(line: Substring) {
        let parts = line.components(separatedBy: " | ")
        guard parts.count >= 2 else { return nil }
        name = parts[0]
        let numbers = parts[1].split(separator: " ").map(String.init)
        if numbers.count == 3, let a = Int64(numbers[0], radix: 16), let b = Int64(numbers[1], radix: 16) {
            made = a
            size = b
            version = numbers[2] == "-" ? nil : numbers[2]
        } else {
            isRead = false
        }
        gaps =
            parts.count < 3
            ? []
            : parts[2].components(separatedBy: ", ").map { text in
                var text = text
                var gap = Gap(file: "")
                if text.hasPrefix("later ") {
                    gap.late = true
                    text.removeFirst(6)
                }
                if text.hasSuffix(" (empty)") {
                    gap.empty = true
                    text.removeLast(8)
                }
                let i = text.firstIndex(of: "!")
                gap.file = String(text[..<(i ?? text.endIndex)])
                gap.function = i.map { String(text[text.index(after: $0)...]) }
                return gap
            }
    }
}

/// Looks at all program files of the game.
struct Programs {
    // later: the game runs, or its files are just being changed
    enum Outcome {
        case done([Program])
        case later
        case unable(String)
    }

    let places: Places
    var stop: () -> Bool  // called again and again; true ends the look
    private let files = FileManager.default

    init(_ places: Places, stop: (() -> Bool)? = nil) {
        self.places = places
        self.stop = stop ?? { !Playing(places).isIdle }
    }

    /// The folder of the game, from Petit Mac's note.
    static func folder(_ places: Places) -> String? {
        let record =
            FileManager.default.contents(atPath: places.gameRecord).flatMap {
                try? JSONSerialization.jsonObject(with: $0)
            } as? [String: Any]
        return (record?["installDirectoryPath"] as? String).flatMap { $0.hasPrefix("/") && $0.count < 1024 ? $0 : nil }
    }

    /// macOS asks you before a program may look into some folders. We never look there, so nothing asks.
    static func isPrivate(_ folder: String, home: String) -> Bool {
        let folder = (realPath(folder) ?? folder) + "/"
        return [
            "/Volumes/", "/Network/", home + "/Desktop/", home + "/Documents/", home + "/Downloads/",
            home + "/Library/Mobile Documents/", home + "/Library/CloudStorage/", home + "/Library/Containers/",
            home + "/Library/Group Containers/", home + "/Pictures/", home + "/Movies/", home + "/Music/",
        ].contains { folder.lowercased().hasPrefix($0.lowercased()) }
    }

    private var windows: String { places.wine + "/lib/wine/x86_64-windows" }
    /// Where Wine looks for a file that the game doesn't bring along.
    private var libraries: [String] {
        [places.runtime + "/dxmt/wine/x86_64-windows", windows, places.windowsFolder + "/drive_c/windows/system32"]
    }

    /// Petit Mac puts one of its own words behind the names of two files while the game runs.
    private static func plain(_ name: String) -> String {
        let n = name.lowercased()
        return n.hasSuffix(".petitmac-hidden") ? String(n.dropLast(16)) : n
    }

    private func programs(_ folder: String) -> [(name: String, path: String)] {
        var out: [(String, String)] = []
        for (inside, before) in [
            ("", ""), ("/PetitPlanet_Data/Plugins", "Plugins/"), ("/PetitPlanet_Data/Plugins/x86_64", "Plugins/"),
        ] {
            for name in ((try? files.contentsOfDirectory(atPath: folder + inside)) ?? []).sorted().prefix(2000) {
                let plain = Programs.plain(name)
                guard plain.hasSuffix(".exe") || plain.hasSuffix(".dll") || plain.hasSuffix(".sys") else { continue }
                out.append(
                    (
                        before + (plain == name.lowercased() ? name : String(name.dropLast(16))),
                        folder + inside + "/" + name
                    ))
            }
        }
        return out
    }

    /// Changes whenever one of the files changes that are looked at here. Nil when that can't be said.
    func key() -> String? {
        guard let folder = Programs.folder(places), !Programs.isPrivate(folder, home: places.home) else { return nil }
        var words: [String] = []
        for p in programs(folder) {
            var s = stat()
            if stat(p.path, &s) == 0 { words.append("\(p.name) \(s.st_size) \(s.st_mtimespec.tv_sec)") }
        }
        guard !words.isEmpty else { return nil }
        for path in [places.wine + "/version", places.layerVersion] {
            words.append(files.contents(atPath: path).map { String(decoding: $0.prefix(200), as: UTF8.self) } ?? "-")
        }
        for path in libraries.prefix(2) {
            var s = stat()
            words.append(stat(path, &s) == 0 ? "\(s.st_mtimespec.tv_sec)" : "-")
        }
        return String(hex(Data(words.joined(separator: "\n").utf8)).prefix(16))
    }

    func look() -> Outcome {
        guard let folder = Programs.folder(places) else { return .unable("Petit Mac doesn't say where the game is.") }
        guard !Programs.isPrivate(folder, home: places.home) else {
            return .unable("The game is in a folder that macOS protects, so its files were not looked at.")
        }
        let all = programs(folder)
        guard all.contains(where: { $0.name.lowercased() == Known.game.lowercased() }) else {
            return .unable("The game's program was not found.")
        }
        guard !stop() else { return .later }

        var there: [String: [String]] = [:]  // every library by its name in small letters
        for f in libraries {
            for name in (try? files.contentsOfDirectory(atPath: f)) ?? [] {
                there[name.lowercased(), default: []].append(f + "/" + name)
            }
        }
        guard let table = there["apisetschema.dll"]?.first, let groups = try? ProgramFile.groups(table),
            ["ntdll.dll", "kernel32.dll", "ucrtbase.dll"].allSatisfy({ there[$0] != nil })
        else { return .unable("Petit Mac's Wine is not complete, or it is another kind than expected.") }
        // the game's own files come first
        for p in all { there[Programs.plain((p.path as NSString).lastPathComponent)] = [p.path] }

        /// What a file offers, and whether a function in it is empty. Kept, because many programs ask for the same
        /// files. Nil: it can't be read.
        var known: [String: [String: Bool]?] = [:]
        func offers(_ path: String) -> [String: Bool]? {
            if let done = known[path] { return done }
            let found = try? ProgramFile.reading(path) { p in
                try Dictionary(uniqueKeysWithValues: p.offers().map { ($0, p.isEmpty($0, at: $1)) })
            }
            known[path] = .some(found)
            return found
        }

        /// The game may bring a file along in another of its folders.
        lazy var elsewhere: Set<String> = {
            var out: Set<String> = []
            var n = 0
            for case let path as String in files.enumerator(atPath: folder) ?? FileManager.DirectoryEnumerator() {
                n += 1
                if n > 200_000 { break }
                if path.lowercased().hasSuffix(".dll") || path.lowercased().hasSuffix(".sys") {
                    out.insert((path as NSString).lastPathComponent.lowercased())
                }
            }
            return out
        }()

        var out: [Program] = []
        for (name, path) in all {
            if stop() { return .later }
            var program = Program(name: Programs.printable(name))
            guard
                let needs = try? ProgramFile.reading(
                    path,
                    { p in
                        program.made = p.made
                        program.size = p.size
                        program.version = p.version()
                        return try p.needs()
                    })
            else {
                program.isRead = false
                out.append(program)
                continue
            }
            var gaps: Set<Program.Gap> = []
            for need in needs {
                var file = need.file.contains(".") ? need.file : need.file + ".dll"
                if file.hasPrefix("api-") || file.hasPrefix("ext-"), there[file] == nil {
                    let group = file.dropLast(4)
                    let short = group.lastIndex(of: "-").map { String(group[..<$0]) } ?? String(group)
                    guard let host = groups[short], !host.isEmpty else {
                        gaps.insert(.init(file: Programs.printable(file), late: need.late))
                        continue
                    }
                    file = host
                }
                guard let paths = there[file] else {
                    if !elsewhere.contains(file) { gaps.insert(.init(file: Programs.printable(file), late: need.late)) }
                    continue
                }
                let answers = paths.map(offers)
                // one can't be read, so nothing is claimed about it
                guard !answers.contains(where: { $0 == nil }) else { continue }
                for function in need.functions {
                    let found = answers.compactMap { $0![function] }
                    if found.isEmpty || found.allSatisfy({ $0 }) {
                        gaps.insert(
                            .init(
                                file: Programs.printable(file), function: Programs.printable(function),
                                empty: !found.isEmpty, late: need.late))
                    }
                }
            }
            program.gaps = gaps.sorted { $0.words < $1.words }
            out.append(program)
        }
        return .done(out)
    }

    /// Names come from outside and end up in the report. Only plain characters are kept, and not too many.
    static func printable(_ text: String) -> String {
        String(
            text.unicodeScalars.prefix(160).map {
                (33...126).contains($0.value) && !"|,`".unicodeScalars.contains($0) ? Character($0) : "?"
            })
    }
}

/// What the program files say about a version of the game, compared with one that is known to run.
struct Judgement: Codable, Equatable {
    enum Level: Int, Codable { case fine, crash, start }
    var level = Level.fine
    var reasons: [String] = []  // what speaks against it, in full sentences
    var remark: String?  // something new that is probably harmless
    var notes: [String] = []  // everything that is different, for the report

    /// Only what is new counts: a file that asked for something missing before, and ran, may go on doing so.
    init(_ now: [Program], known: [Program]) {
        let before = Dictionary(known.map { ($0.name.lowercased(), $0) }) { a, _ in a }
        var missing: [(String, [Program.Gap])] = []
        var parts: [(String, [Program.Gap])] = []
        var functions: [(String, [Program.Gap])] = []
        var odd: [String] = []
        var unread: [String] = []
        for p in now {
            let old = before[p.name.lowercased()]
            // looked for later until now, and at the start from now on: that is new
            let new = p.gaps.filter { gap in
                !(old?.gaps.contains { $0.file == gap.file && $0.function == gap.function && (gap.late || !$0.late) }
                    ?? false)
            }
            let short = p.name.split(separator: "/").last.map(String.init) ?? p.name
            if old == nil {
                notes.append("new: \(p.line)")
            } else if let old, p.made != old.made || p.size != old.size || p.isRead != old.isRead {
                notes.append(
                    "changed: \(p.name)"
                        + (p.version != old.version
                            ? ", version \(p.version ?? "unknown") instead of \(old.version ?? "unknown")" : "")
                        + (p.isRead ? "" : ", can't be read"))
            }
            if old != nil, !new.isEmpty {
                notes.append(
                    "\(p.name) now asks for: " + new.prefix(40).map(\.words).joined(separator: ", ")
                        + (new.count > 40 ? " and \(new.count - 40) more" : ""))
            }
            if !p.isRead, old?.isRead != false, !p.isDriver { unread.append(short) }
            // the protection's drivers always asked for things that aren't there
            guard !new.isEmpty, !p.isDriver, !p.isExtra else { continue }
            let now = new.filter { !$0.late }
            let files = now.filter { $0.function == nil }
            let calls = now.filter { $0.function != nil }
            // new plugins often ask for shops that aren't there
            let couldLoad = old.map { !$0.gaps.contains { !$0.late && $0.function == nil } } ?? !p.isPlugin
            let wasWhole = old.map { !$0.gaps.contains { !$0.late } } ?? !p.isPlugin
            if !files.isEmpty, couldLoad {
                if p.isPlugin { parts.append((short, files)) } else { missing.append((short, files)) }
            } else if !calls.isEmpty, wasWhole {
                functions.append((short, calls))
            } else {
                odd.append(short)
            }
        }
        for old in known where !now.contains(where: { $0.name.lowercased() == old.name.lowercased() }) {
            notes.append("gone: \(old.name)")
        }
        func list(_ names: [String]) -> String {
            names.count < 3
                ? names.joined(separator: " and ")
                : names.prefix(2).joined(separator: ", ") + " and \(names.count - 2) more"
        }
        func file(_ found: [(String, [Program.Gap])]) -> String {
            "\(list(found.map(\.0))) need\(found.count == 1 ? "s" : "") \(list(Array(Set(found.flatMap { $0.1.map(\.file) })).sorted())), which Petit Mac doesn't have"
        }
        if !missing.isEmpty {
            level = .start
            reasons.append(file(missing) + ", so the game may not start.")
        }
        if !parts.isEmpty {
            level = .start
            reasons.append(file(parts) + ", so the game or a part of it may not start.")
        }
        if !functions.isEmpty {
            let n = Set(functions.flatMap { $0.1 }).count
            level = max(level, .crash)
            reasons.append(
                "\(list(functions.map(\.0))) ask\(functions.count == 1 ? "s" : "") Windows for \(n == 1 ? "something" : "\(n) things") that Petit Mac doesn't have, so the game may crash."
            )
        }
        if !unread.isEmpty {
            remark =
                "\(list(unread)) could not be read, so nothing is known about \(unread.count == 1 ? "it" : "them")."
        } else if !odd.isEmpty {
            remark = "\(list(odd)) \(odd.count == 1 ? "is" : "are") new or different, which is probably harmless."
        }
        if notes.count > 60 { notes = notes.prefix(60) + ["and \(notes.count - 60) more"] }
    }

    init() {}

    /// So many files can't be missing at once: then Petit Mac is just being updated, or it is damaged.
    static func isPlausible(_ now: [Program], known: [Program]) -> Bool {
        let before = Set(known.flatMap(\.gaps).filter { $0.function == nil }.map(\.file))
        return Set(now.flatMap(\.gaps).filter { $0.function == nil && !$0.late }.map(\.file)).subtracting(before).count
            < 8
    }
}

extension Judgement.Level: Comparable { static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue } }
