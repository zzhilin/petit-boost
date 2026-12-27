import Foundation

/// How one start of the game went, seen from outside: how long it ran, how it ended, and how far our library says it
/// came. This tells a version of the game that doesn't start from one where you just looked in for a minute.
struct Session: Codable, Equatable {
    // our library was loaded, the game made its first image, it drew something
    enum Stage: Int, Codable { case unknown, loaded, image, draws }

    enum Failure: Equatable {
        case complaint  // the game's protection wrote down an error
        case ended  // it ended by itself, and not the way it usually does
        case dark  // it never drew anything
    }

    var started = Date(), seconds = 0.0
    var version: String?, build: String?  // of the game
    // tells its program files and Petit Mac's Wine from others, see Programs.key
    var files: String?
    var petitMac: String?, app: String?  // the version of Petit Mac, and our build
    var status: Int32?  // how it ended, in the way of wait()
    var stage = Stage.unknown
    var complaint = false
    var idle: [String]?  // the switches whose part did nothing, see LibraryLog

    /// It ran as it should. How it ended doesn't matter after five minutes.
    var isGood: Bool { seconds >= 300 && !complaint && !isDark }
    private var isDark: Bool { stage == .loaded || stage == .image }

    var code: Int32? { status.flatMap { $0 & 0x7f == 0 ? $0 >> 8 & 0xff : nil } }
    private var signal: Int32? { status.flatMap { $0 & 0x7f == 0 ? nil : $0 & 0x7f } }
    /// Not when you or macOS closed it (1, 2, 3, 9, 15).
    private var crashed: Bool { signal.map { [4, 5, 6, 7, 8, 10, 11].contains($0) } ?? false }

    /// How it ended, for the report.
    var end: String {
        code.map { "exit code \($0)" } ?? signal.map {
            crashed ? "crashed, signal \($0)" : "closed from outside, signal \($0)"
        } ?? "not known how"
    }

    /// Did this start go wrong? `usual`: the codes with which the game ended after sessions that went well. A game that
    /// has drawn something may simply have been quit in its own menu, and nobody knows what code that gives until it
    /// was seen.
    func failure(usual: [Int32]) -> Failure? {
        if complaint, seconds < 600 { return .complaint }
        let odd = crashed || (code ?? 0) != 0
        if isDark { return seconds >= 60 || odd ? .dark : nil }
        guard seconds < 300, odd else { return nil }
        return crashed || !usual.isEmpty && !usual.contains(code!) ? .ended : nil
    }

    /// Is this the same game in the same surroundings?
    func isLike(_ other: Session) -> Bool {
        version == other.version && build == other.build && files == other.files && petitMac == other.petitMac
    }

    /// Did the last start go wrong? What has run well here before may end badly once, so then it has to happen twice in
    /// a row.
    static func failure(_ all: [Session], usual: [Int32]) -> (Session, Failure)? {
        guard let last = all.last, let failure = last.failure(usual: usual) else { return nil }
        let before = all.dropLast().filter(last.isLike)
        if failure != .complaint, before.contains(where: \.isGood), before.last?.failure(usual: usual) == nil {
            return nil
        }
        return (last, failure)
    }
}

/// What our library wrote down about the last start of the game.
struct LibraryLog {
    /// Does the game still use the shaders that Petit Boost knows? See Sources/GameLibrary/fits.h.
    struct Fits: Codable, Equatable {
        var seen: Int, usual: Int  // so many of the shaders that every session had before
        var made: Int, minutes: Int  // of all shaders so far, and so long after the world was loaded
        var without = ""  // the ones that are missing
        var library: String  // which build of our library says so
        var version: String?  // of the game
        var written: Date
        var again = false  // the session before was low as well, and for the same reason

        /// In any five minutes of the four recorded sessions at least 37 of 41 were there. But a list made from three
        /// of them found only 63 % in the fourth, so a new place can look like this too.
        var isLow: Bool { minutes >= 5 && usual > 0 && seen * 4 < usual * 3 }
        /// Below half the game has changed. Between that and three quarters two sessions in a row have to say so.
        var isBad: Bool { isLow && (seen * 2 < usual || again) }
        /// Two unusual places lack different ones. What an update has changed is missing everywhere.
        func lacksSame(as other: Fits) -> Bool {
            Set(without.split(separator: " ")).intersection(other.without.split(separator: " ")).count * 4 > usual
        }
    }

    /// With fewer shaders in all the count says nothing, for example in a small place. In the recordings and in DXMT's
    /// own store 15 to 31 of the 41 were there when 200 shaders had been made, and 32 to 40 after 400. The two sessions
    /// with a whole log made 621 and 653.
    static let enough = 400

    let library: String, written: Date
    /// Switches that are on, but their part (or some of it, for the graphics) found another Wine, graphics layer or
    /// macOS than it knows. Then it writes one line that ends like this, and does nothing.
    var idle: [Fix] = []
    var stage = Session.Stage.unknown
    var fits: Fits?

    /// Nil when there is no log, or none that was last written between `since` and `until`.
    init?(_ places: Places, since: Date = .distantPast, until: Date = .distantFuture) {
        guard let facts = try? FileManager.default.attributesOfItem(atPath: places.gameLog),
            let made = facts[.modificationDate] as? Date, made >= since, made <= until,
            let size = facts[.size] as? Int, size < 64 << 20,
            let data = FileManager.default.contents(atPath: places.gameLog)
        else { return nil }
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = lines.first, first.hasPrefix("Petit Boost ") else { return nil }
        library = String(first.dropFirst(12))
        written = made
        guard !lines.contains(where: { $0.hasPrefix("paused after failed starts") }) else { return }

        var draws = false
        var counts = false
        var image = false
        for line in lines
        where line.hasPrefix("fits: ") || line.hasPrefix("the first image") || line == "texture reads: active" {
            if line == "texture reads: active" {
                counts = true
            } else if line == "fits: the game draws" {
                draws = true
            } else if line.hasPrefix("the first image") {
                image = true
            } else if line.hasPrefix("fits: without ") {
                fits?.without = String(line.dropFirst(14).prefix(600))
            } else {
                let n = line.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                if n.count == 4, line.contains("usual shaders"), n[2] >= LibraryLog.enough {
                    fits = Fits(seen: n[0], usual: n[1], made: n[2], minutes: n[3], library: library, written: made)
                }
            }
        }
        guard library == Package.current?.info["PetitBoostLibraryBuild"] as? String else { return }
        let parts: [Substring: Fix] = [
            "window": .window, "pointer": .pointer, "timers": .timer, "dock": .dock, "smooth": .smooth,
        ]
        let off = lines.filter {
            ($0.hasSuffix("doing nothing") || $0.hasSuffix("does nothing")) && !$0.hasPrefix("paused")
        }.map { parts[$0.prefix { $0 != ":" }] ?? .graphics }
        idle = Fix.allCases.filter(off.contains)
        // Libraries from before these lines existed say nothing about how far the game came.
        guard image || lines.contains(where: { $0.hasPrefix("loaded, waiting for the first image") }) else { return }
        // without the part that counts them nobody knows, so nothing is claimed
        stage = !image ? .loaded : draws || !counts ? .draws : .image
    }
}

/// Follows the running game, to know when and how it ended.
final class GameWatch {
    private(set) var pid: pid_t?
    private var queue: Int32 = -1, source: DispatchSourceRead?
    private var started = Date(), ended: Date?, status: Int32?

    deinit { source?.cancel() }

    func follow(_ pid: pid_t) {
        stop()
        self.pid = pid
        started = Playing.started(pid) ?? Date()
        ended = nil
        status = nil
        // macOS tells the way a program ended only here, not through DispatchSource.
        queue = kqueue()
        guard queue >= 0 else { return }
        var change = kevent(
            ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
            fflags: UInt32(truncatingIfNeeded: NOTE_EXIT) | UInt32(truncatingIfNeeded: NOTE_EXITSTATUS), data: 0,
            udata: nil)
        // it is gone already
        guard kevent(queue, &change, 1, nil, 0, nil) == 0 else {
            close(queue)
            queue = -1
            ended = Date()
            return
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: queue, queue: .main)
        let f = queue
        source.setEventHandler { [weak self] in self?.read() }
        source.setCancelHandler { close(f) }
        source.resume()
        self.source = source
    }

    private func read() {
        var event = kevent()
        var now = timespec()
        guard queue >= 0, ended == nil, kevent(queue, nil, 0, &event, 1, &now) == 1 else { return }
        ended = Date()
        if event.fflags & UInt32(truncatingIfNeeded: NOTE_EXITSTATUS) != 0 {
            status = Int32(truncatingIfNeeded: event.data)
        }
        source?.cancel()
        source = nil
        queue = -1
    }

    private func stop() {
        source?.cancel()
        source = nil
        queue = -1
        pid = nil
    }

    /// The game has ended. Nil when none was followed.
    func finish() -> Session? {
        guard pid != nil else { return nil }
        read()
        var s = Session()
        s.started = started
        s.seconds = max(0, (ended ?? Date()).timeIntervalSince(started))
        s.status = status
        stop()
        return s
    }
}
