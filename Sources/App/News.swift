import AppKit
import UserNotifications

/// A new version of the game can fail to start in Petit Mac, or make parts of Petit Boost useless. You are told when
/// something speaks for that, before you play if possible. A harmless update is only a quiet line in the panel. The
/// newest version comes from the public service that Petit Mac asks as well. The question holds nothing about you or
/// this Mac, and it is never asked while the game runs.

/// What we know about versions of the game. Kept in a file, so that nothing is told twice.
struct Versions: Codable, Equatable {
    var newest: String?  // can be installed now
    var announced: String?  // comes next, not out yet
    var checked: Date?  // when the service last gave an answer
    var told: [String] = []  // stories macOS has shown a notification for
    var read: [String] = []  // stories you answered with "Got It"

    static func load(_ places: Places) -> Versions { Kept.load(Versions.self, places.versions) ?? Versions() }
    func save(_ places: Places) { Kept.save(self, places.versions, places) }

    /// What Petit Mac notes about the installed game: its version, which build of that version, and what is being done
    /// with it.
    static func record(_ places: Places) -> (version: String?, build: String?, status: String?) {
        let record =
            FileManager.default.contents(atPath: places.gameRecord).flatMap {
                try? JSONSerialization.jsonObject(with: $0)
            } as? [String: Any]
        let status = record?["status"] as? String
        // the number stays there when the game's folder was thrown away
        if status == "notInstalled" { return (nil, nil, status) }
        return (
            (record?["installedVersion"] as? String).flatMap(clean),
            (record?["installedBuildID"] as? String).flatMap(clean), status
        )
    }

    /// The version Petit Mac has installed, or nil when there is none.
    static func installed(_ places: Places) -> String? { record(places).version }

    /// Versions come from outside. Only something that looks like one is used.
    static func clean(_ text: String) -> String? {
        let good = Set("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ._-")
        return (1...24).contains(text.count) && text.allSatisfy(good.contains) && text.contains(where: \.isNumber)
            ? text : nil
    }

    /// 1.10 is newer than 1.9. When a version isn't made of numbers, any difference counts, as in Petit Mac.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) }
        let y = b.split(separator: ".").map { Int($0) }
        guard !x.contains(nil), !y.contains(nil) else { return a != b }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i]! : 0
            let q = i < y.count ? y[i]! : 0
            if p != q { return p > q }
        }
        return false
    }
}

/// Something you should know before you start the game, the most important first.
enum Story: Equatable {
    case paused  // the fixes switched themselves off
    case petitMac(String)  // Petit Mac brings graphics files we don't know, so the fixes stay out
    case failed(Session, Session.Failure)  // the last start of the game went wrong
    case against(String, Judgement.Level, [String], isInstalled: Bool)  // this version may not run, and why
    case petitMacFirst(String, String)  // a newer Petit Mac was made for this version
    case slower(LibraryLog.Fits)  // the game runs, but speedups no longer find what they replace
    // the game runs, but these parts don't know Petit Mac's Wine or macOS any more; and the versions with which that
    // was
    case idle([Fix], String)

    static let advice = "Click Copy Report and paste it into an issue on Petit Boost's GitHub page."

    /// Under this name it is remembered.
    var id: String {
        switch self {
        case .paused: "paused"
        case .petitMac(let now): "petit mac \(now)"
        // at most once a day
        case .failed(let s, _):
            "failed \(s.version ?? "") \(s.build ?? "") \(Int(Calendar.current.startOfDay(for: s.started).timeIntervalSince1970 / 86400))"
        case .against(let version, let level, _, _): "against \(version) \(level == .fine ? "others" : "\(level)")"
        case .petitMacFirst(let release, _): "petit mac \(release) first"
        case .slower(let fits): "slower \(fits.version ?? "") \(fits.library)"
        // the next Petit Mac can stop the same parts again
        case .idle(let parts, let versions): "idle \(versions) \(parts.map(\.rawValue).joined(separator: " "))"
        }
    }

    var title: String {
        switch self {
        case .paused: "Petit Boost switched itself off"
        case .petitMac(let now): "Petit Mac is now \(now)"
        case .failed(let s, .dark): "Petit Planet \(s.version ?? "") showed no picture"
        // from 100 seconds on the text speaks of minutes
        case .failed(let s, _):
            "Petit Planet \(s.version ?? "") \(s.seconds < 100 ? "did not start" : "ended too soon")"
        case .against(let version, .start, _, _): "Petit Planet \(version) may not start"
        case .against(let version, .crash, _, _): "Petit Planet \(version) may crash"
        case .against(let version, .fine, _, _): "Trouble with Petit Planet \(version)?"
        case .petitMacFirst: "Update Petit Mac first"
        case .slower, .idle: "Petit Boost needs an update"
        }
    }

    var text: String {
        switch self {
        case .paused:
            return "The game ended in its first minute three times in a row. Open the panel to turn the fixes back on."
        case .petitMac:
            return "It brings graphics files Petit Boost doesn't know, so the game runs without the fixes. "
                + Story.advice
        case .failed(let s, let how):
            let time = Letter.length(s.seconds)
            let what =
                switch how {
                case .complaint: "Its protection reported an error, and the game ended after \(time)."
                case .ended: "It ended by itself after \(time)."
                case .dark: "It ran for \(time) without drawing anything."
                }
            return what + " " + Story.advice
        case .against(_, let level, let reasons, let isInstalled):
            let unsure = level == .fine ? "" : " Only the first start can show it for sure."
            return reasons.joined(separator: " ") + unsure + " Before you \(isInstalled ? "play" : "install") it: "
                + Story.advice.prefix(1).lowercased() + Story.advice.dropFirst()
        case .slower(let fits):
            return
                "The game has changed and runs slower than it could: Petit Boost found only \(fits.seen) of \(fits.usual) drawing steps that were there in every session before. "
                + Story.advice + " Much lower graphics settings can have the same effect."
        case .idle(let parts, _):
            return
                "Petit Mac or macOS has changed, and Petit Boost doesn't know the new one yet. The game runs, but without these fixes or parts of them: \(parts.map(\.title).joined(separator: ", ")). "
                + Story.advice
        case .petitMacFirst(let release, let version):
            return
                "Petit Mac \(release) is out, and it was changed for Petit Planet \(version). Install it before you play the new version."
        }
    }

    var words: String { title + (title.hasSuffix("?") ? " " : ". ") + text }

    /// The panel tells these with the state of the fixes.
    var isState: Bool {
        switch self {
        case .petitMac, .paused: true
        default: false
        }
    }
}

extension Report {
    /// Worked out anew each time from what was found, so a story ends by itself, for example when the next start goes
    /// well.
    var stories: [Story] {
        guard isSetUp, on[.news] == true else { return [] }
        var list: [Story] = []
        if paused { list.append(.paused) } else if layer == .unknown, let petitMac { list.append(.petitMac(petitMac)) }
        guard let installed else { return list }
        return list
            + findings.stories(
                installed: installed, newest: newest ?? installed, petitMac: petitMac, app: app, library: library
            ).filter {
                // the pause tells that already
                if case .failed(let s, _) = $0, paused, s.stage != .unknown { false } else { true }
            }
    }

    var unread: [Story] { stories.filter { !versions.read.contains($0.id) } }

    /// The newest version that is out. Petit Mac can know of an update before we do.
    private var newest: String? {
        versions.newest.map { new in installed.map { Versions.isNewer(new, than: $0) ? new : $0 } ?? new }
    }

    /// The line under the switch: that somebody looks, and what was found.
    var newsLine: String {
        guard let installed else {
            return files == .installed || files == nil
                ? "Petit Mac doesn't say which version you have." : "The game isn't installed yet."
        }
        if stories.contains(where: { !$0.isState }) { return "You have \(installed). Read the warning above." }
        if let line = findings.quietLine(installed: installed, newest: newest ?? installed) { return line }
        guard let checked = versions.checked, let newest else { return "You have \(installed). Not checked yet." }
        let clock = DateFormatter()
        clock.dateStyle = Calendar.current.isDateInToday(checked) ? .none : .medium
        clock.timeStyle = .short
        let next =
            versions.announced.flatMap { Versions.isNewer($0, than: newest) ? ", \($0) is announced" : nil } ?? ""
        return "\(newest) is the newest\(next). Checked \(clock.string(from: checked))."
    }
}

/// The service that knows the newest version.
enum VersionService {
    typealias Answer = (newest: String, announced: String?)
    static let game = "viiywh5G2H"
    static let url = URL(
        string:
            "https://sg-hyp-api.hoyoverse.com/hyp/hyp-connect/api/getGameBranches?launcher_id=VYTpXlbWo8&game_ids%5B%5D=\(game)"
    )!

    /// Answers on the main thread; nil when there is no usable answer, for example offline.
    static func ask(_ places: Places, _ answer: @escaping (Answer?) -> Void) {
        if places.practice {  // a stand-in home never uses the network
            let data = FileManager.default.contents(atPath: places.home + "/stand-in-service")
            DispatchQueue.main.async { answer(data.flatMap(read)) }
            return
        }
        DispatchQueue.global(qos: .utility).async {
            guard isFarAway(url) else {
                DispatchQueue.main.async { answer(nil) }
                return
            }
            let session = session()
            session.dataTask(with: url) { data, response, _ in
                let good = (response as? HTTPURLResponse)?.statusCode == 200 ? data : nil
                DispatchQueue.main.async { answer(good.flatMap(read)) }
            }.resume()
            session.finishTasksAndInvalidate()
        }
    }

    /// macOS asks you before an app may reach something in your own network. The servers we ask are never there. If
    /// their names lead there all the same, for example to the sign-in page of a hotel, we don't go. Behind a proxy
    /// only the proxy goes to them. False also without a network. Can take a while, so never on the main thread.
    static func isFarAway(
        _ url: URL, _ settings: CFDictionary? = CFNetworkCopySystemProxySettings()?.takeRetainedValue()
    ) -> Bool {
        let ways =
            settings.flatMap { CFNetworkCopyProxiesForURL(url as CFURL, $0).takeRetainedValue() as? [[String: Any]] }
            ?? []
        if ways.contains(where: { $0[kCFProxyTypeKey as String] as? String != kCFProxyTypeNone as String }) {
            return true
        }
        var found: UnsafeMutablePointer<addrinfo>?
        var own: UnsafeMutablePointer<ifaddrs>?
        guard getaddrinfo(url.host, nil, nil, &found) == 0, let found else { return false }
        defer { freeaddrinfo(found) }
        guard getifaddrs(&own) == 0, let own else { return false }
        defer { freeifaddrs(own) }
        for address in sequence(first: found, next: \.pointee.ai_next).compactMap(\.pointee.ai_addr) {
            // not the ones of a VPN, macOS doesn't ask about those
            for i in sequence(first: own, next: \.pointee.ifa_next).map(\.pointee)
            where i.ifa_flags & UInt32(IFF_BROADCAST) != 0 {
                guard let mine = i.ifa_addr, let mask = i.ifa_netmask,
                    mine.pointee.sa_family == address.pointee.sa_family
                else { continue }
                let bytes = mine.pointee.sa_family == AF_INET6 ? 8..<24 : 4..<8
                let (a, b, m) = (UnsafeRawPointer(address), UnsafeRawPointer(mine), UnsafeRawPointer(mask))
                func byte(_ p: UnsafeRawPointer, _ n: Int) -> UInt8 { p.load(fromByteOffset: n, as: UInt8.self) }
                if bytes.allSatisfy({ (byte(a, $0) ^ byte(b, $0)) & byte(m, $0) == 0 }) { return false }
            }
        }
        return true
    }

    /// Everything we ask in the network goes through this. Keeps no cookies, no cache and no passwords, doesn't tell
    /// who asks, and never makes macOS ask you anything.
    static func session() -> URLSession {
        let plain = URLSessionConfiguration.ephemeral
        plain.httpShouldSetCookies = false
        plain.httpCookieAcceptPolicy = .never
        plain.urlCache = nil
        plain.urlCredentialStorage = nil
        plain.timeoutIntervalForRequest = 15
        plain.timeoutIntervalForResource = 30
        plain.waitsForConnectivity = true  // for example right after login, but not longer than these 30 seconds
        // by default macOS would send this app's name and your languages
        plain.httpAdditionalHeaders = ["User-Agent": "version-check/1", "Accept-Language": "en"]
        Quiet.prepare(plain)
        // it keeps the delegate as long as it is needed
        return URLSession(configuration: plain, delegate: Quiet(), delegateQueue: nil)
    }

    /// A proxy or a server can want a password or a certificate. macOS then asks you, in a window that stays until you
    /// answer. No news is worth that: what we asked ends there, as if there were no network. Only the usual check of
    /// the server's own certificate goes on.
    final class Quiet: NSObject, URLSessionTaskDelegate {
        /// For a proxy from macOS' settings the delegate alone comes too late: macOS asks you first. The first switch
        /// turns that off, the second one the sign-in window of a company. WebKit uses both, but they have no public
        /// name. A macOS without the first one gets our question without any proxy.
        static func prepare(
            _ plain: URLSessionConfiguration,
            _ switches: [String] = ["_preventsSystemHTTPProxyAuthentication", "_preventsAppSSO"]
        ) {
            let there = switches.filter { plain.responds(to: NSSelectorFromString("set\($0):")) }
            for name in there { plain.setValue(true, forKey: name) }
            if there.first != switches.first { plain.connectionProxyDictionary = [:] }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
            completionHandler answer: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            answer(
                challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                    ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
        }
    }

    static func read(_ data: Data) -> Answer? {
        guard data.count < 1 << 20, let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let branches = (all["data"] as? [String: Any])?["game_branches"] as? [[String: Any]],
            let ours = branches.first(where: { ($0["game"] as? [String: Any])?["id"] as? String == game })
        else { return nil }
        func tag(_ name: String) -> String? {
            ((ours[name] as? [String: Any])?["tag"] as? String).flatMap(Versions.clean)
        }
        return tag("main").map { ($0, tag("pre_download")) }
    }
}

/// Decides when to look, when to ask and when to tell. Everything happens on the main thread, except looking at files.
final class Newsroom {
    // seconds from an answer to the next question: at the least, and when nothing happens
    static let pause = 600.0, period = 3 * 3600.0

    private let places: Places
    private var timer: Timer?, asking = false, tries = 0
    private var looking = false  // at the game's program files
    private var asked: (about: String, at: Date)?  // the last question about other players' reports
    private var shown: Set<String> = []  // what our panel has shown by itself since Petit Mac was opened
    private let game = GameWatch()
    private var played = Session()  // what was installed when that game was started

    var ask: (@escaping (VersionService.Answer?) -> Void) -> Void
    var askOthers: (String, @escaping (Others?) -> Void) -> Void
    // seconds until the next try when there was no answer; later tries wait longer
    var again = 3.0
    // seconds: a game that ran for so long has loaded our library, if it can find it
    var long = 300.0
    var canNotify: () -> Bool = { true }  // you allow notifications
    var notify: (Story) -> Void = { _ in }  // a notification from macOS
    var popUp: () -> Void = {}  // our panel opens by itself
    // our panel says something else right now. Whoever sets this calls `tell` when it closes
    var isBusy: () -> Bool = { false }
    var changed: () -> Void = {}  // something new to show
    var petitMacIsInFront: () -> Bool

    init(_ places: Places) {
        self.places = places
        ask = { VersionService.ask(places, $0) }
        askOthers = { Others.ask(places, about: $0, $1) }
        petitMacIsInFront = { PetitMac.isInFront(places) }
    }

    func start() {
        let timer = Timer(timeInterval: Newsroom.period, repeats: true) { [weak self] _ in
            self?.tries = 0
            self?.look(ifOlderThan: Newsroom.period / 2)
        }
        timer.tolerance = 600
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // Timers stand still while the Mac sleeps.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.wokeUp() }
        }
        lookNow()
    }

    /// With Petit Mac in front you may click Play any moment.
    private func wokeUp() {
        tries = 0
        if petitMacIsInFront() { lookNow() } else { look(ifOlderThan: Newsroom.period) }
    }

    /// Petit Mac needs a moment before it is in front.
    func petitMacOpened() {
        shown = []
        tries = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.lookNow() }
    }

    /// The game was started before you answered. The panel comes back afterwards.
    func cutShort() { shown = [] }

    /// Petit Mac came to the front, or the game has closed: tells what is known, and asks for more.
    func lookNow() {
        tell()
        lookAtFiles()
        look(ifOlderThan: Newsroom.period)
        lookAround()
    }

    /// Petit Mac has installed or changed the game.
    func gameChanged() {
        tell()
        lookAtFiles()
        lookAround()
    }

    // removed in the meantime: leave nothing behind
    private var isWatching: Bool { places.isOn(.news) && Background(places).isSetUp }

    /// Asks which version is the newest, unless there was an answer not long ago, and tells what is new.
    func look(ifOlderThan age: Double) {
        guard isWatching, !asking, Playing(places).isIdle else { return }
        let last = Versions.load(places).checked ?? .distantPast
        guard abs(last.timeIntervalSinceNow) >= age else { return }  // abs: the clock may have been set back
        asking = true
        ask { [weak self] answer in
            guard let self else { return }
            asking = false
            guard Background(places).isSetUp else { return }
            if let answer {
                tries = 0
                var now = Versions.load(places)
                if now.newest != answer.newest || now.announced != answer.announced {
                    Log.note(
                        "Petit Planet: \(answer.newest) is the newest version\(answer.announced.map { ", \($0) is announced" } ?? "")"
                    )
                }
                now.newest = answer.newest
                now.announced = answer.announced
                now.checked = Date()
                now.save(places)
                lookAround()
            } else if tries < 5 {  // the network can need a moment, for example right after waking up
                tries += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(tries * tries) * again) { [weak self] in
                    self?.look(ifOlderThan: Newsroom.pause)
                }
            }
            tell()
            changed()
        }
    }

    // MARK: finding out

    /// Looks at the program files of the game if they have changed since the last time.
    private func lookAtFiles() {
        guard isWatching, !looking, PetitMac.files(places) == .installed, Playing(places).isIdle else { return }
        looking = true
        let version = Versions.installed(places)
        let before = Findings.load(places)
        DispatchQueue.global(qos: .utility).async { [weak self, places] in
            let programs = Programs(places)
            let key = programs.key()
            let outcome =
                key != nil && key == before.files?.key && version == before.files?.version ? nil : programs.look()
            let isSame = programs.key() == key
            DispatchQueue.main.async {
                guard let self else { return }
                self.looking = false
                // the next occasion looks again
                guard let outcome, isSame, self.isWatching, version == Versions.installed(places),
                    PetitMac.files(places) == .installed
                else { return }
                self.found(outcome, key, version)
            }
        }
    }

    private func found(_ outcome: Programs.Outcome, _ key: String?, _ version: String?) {
        var now = Findings.load(places)
        switch outcome {
        case .later: return
        case .done(let list) where Judgement.isPlausible(list, known: Known.programs):
            let judgement = Judgement(list, known: Known.programs)
            now.files = key.map { .init(key: $0, version: version, judgement: judgement) }
            now.unable = nil
            Log.note(
                "looked at the \(list.count) program files of Petit Planet \(version ?? "?"): \(judgement.reasons.isEmpty ? "nothing speaks against them" : judgement.reasons.joined(separator: " "))"
            )
        case .done:
            now.files = nil
            now.unable = "Petit Mac's Wine is not complete at the moment."
        case .unable(let why):
            now.files = nil
            now.unable = why
        }
        if now != Findings.load(places) { now.save(places) }
        tell()
        changed()
    }

    /// Asks for reports of other players while there is a version that this Petit Boost doesn't know and that hasn't
    /// run well here.
    private func lookAround() {
        guard isWatching, Playing(places).isIdle else { return }
        let versions = Versions.load(places)
        let found = Findings.load(places)
        guard
            let version = [versions.newest, Versions.installed(places)].compactMap({ $0 }).max(by: {
                Versions.isNewer($1, than: $0)
            }), Versions.isNewer(version, than: Known.gameVersion), !found.ranWell(version)
        else { return }
        if let last = found.others, last.version == version, abs(last.asked.timeIntervalSinceNow) < Others.period {
            return
        }
        if let asked, asked.about == version, abs(asked.at.timeIntervalSinceNow) < Newsroom.pause { return }
        asked = (version, Date())
        askOthers(version) { [weak self] answer in
            guard let self, let answer, isWatching else { return }
            asked = nil  // the answer says when
            var now = Findings.load(places)
            if !answer.isRead {
                Log.note("other players: GitHub gave no usable answer about \(version)")
            } else if now.others?.reports != answer.reports || now.others?.release != answer.release {
                Log.note(
                    "other players: \(answer.reports.count) open reports name \(version), weight \(answer.points)\(answer.release.map { ", Petit Mac \($0) was made for it" } ?? "")"
                )
            }
            // what was found before still counts
            if !answer.isRead, now.others?.version == version {
                now.others?.asked = answer.asked
            } else {
                now.others = answer
            }
            now.save(places)
            tell()
            changed()
        }
    }

    /// Called whenever something of the game started or ended. Notes how each start of the game went.
    func follow(_ playing: Playing) {
        // not the helper that starts it
        let now = playing.wine.first {
            Playing.arguments($0).first?.lowercased().hasSuffix(Known.game.lowercased()) == true
        }
        if let now, now != game.pid {
            close()
            game.follow(now)
            played = installed()
        } else if playing.isIdle {
            close()
        }
    }

    /// Noted at the start of the game, because an update can be installed while it still runs.
    private func installed() -> Session {
        let record = Versions.record(places)
        return Session(
            version: record.version, build: record.build, files: Programs(places).key(),
            petitMac: PetitMac.find(places).map(PetitMac.version), app: Package.current?.build)
    }

    private func close() {
        guard let end = game.finish(), isWatching else { return }
        var s = played
        s.started = end.started
        s.seconds = end.seconds
        s.status = end.status
        // a later one belongs to the next start
        let log = LibraryLog(
            places, since: s.started.addingTimeInterval(-0.5), until: s.started.addingTimeInterval(s.seconds + 0.5))
        s.stage = log?.stage ?? .unknown
        s.idle = log?.idle.map(\.rawValue)
        // Not a word from our library, although it is in place, or that place is gone: Petit Mac starts the game in
        // another way now, and all of our parts are missing.
        if s.seconds >= long, Report.logged(places, since: s.started) == nil,
            [.boosted, .outdated, .absent].contains(Layer(places).state())
        {
            s.idle = Fix.shown.filter { places.isOn($0) && ![.monitor, .icon, .names, .news].contains($0) }.map(
                \.rawValue)
        }
        if let folder = Programs.folder(places), !Programs.isPrivate(folder, home: places.home),
            // an old one can lie in the future after the clock was set back
            let made = (try? FileManager.default.attributesOfItem(atPath: folder + "/driverError.log"))?[
                .modificationDate] as? Date
        {
            s.complaint = made >= s.started.addingTimeInterval(-0.5) && made <= Date()
        }
        var now = Findings.load(places)
        now.add(s)
        if var fits = log?.fits {
            fits.version = s.version
            fits.again =
                now.fits.map {
                    $0.isLow && $0.library == fits.library && $0.version == fits.version && fits.lacksSame(as: $0)
                } ?? false
            now.fits = fits
        }
        now.save(places)
        Log.note(
            "the game ran for \(Letter.length(s.seconds)), \(s.end)\(s.complaint ? ", its protection wrote down an error" : "")\(log?.fits.map { ", \($0.seen) of \($0.usual) usual shaders" } ?? "")"
        )
    }

    // MARK: telling

    /// Tells what you have not read yet: in our panel when Petit Mac is in front, or else with one notification.
    func tell() {
        guard places.isOn(.news), !isBusy(), Playing(places).isIdle else { return }
        let report = Report(places)
        let unread = report.unread
        if !report.paused { forgetPause() }
        if petitMacIsInFront() {
            let new = unread.filter { !shown.contains($0.id) }
            guard new.isEmpty else {
                shown.formUnion(new.map(\.id))
                _ = Letter.write(report, places)
                Log.note("shown: \(new.map(\.title).joined(separator: ", "))")
                popUp()
                return
            }
        }
        var now = Versions.load(places)
        let new = unread.filter { !now.told.contains($0.id) && !shown.contains($0.id) }
        guard let first = new.first, canNotify() else { return }
        _ = Letter.write(report, places)
        Log.note("told: \(new.map(\.title).joined(separator: ", "))")
        notify(first)  // one is enough, the panel shows them all
        now.told = Array((now.told + new.map(\.id)).suffix(20))
        now.save(places)
    }

    /// The fixes are on again. Should they switch themselves off once more, that is news again.
    private func forgetPause() {
        let id = Story.paused.id
        shown.remove(id)
        var now = Versions.load(places)
        guard now.told.contains(id) || now.read.contains(id) else { return }
        now.told.removeAll { $0 == id }
        now.read.removeAll { $0 == id }
        now.save(places)
    }

    /// You have seen what the panel shows.
    static func markRead(_ stories: [Story], _ places: Places) {
        guard !stories.isEmpty else { return }
        var now = Versions.load(places)
        now.read = Array((now.read + stories.map(\.id)).suffix(20))
        now.save(places)
    }
}

/// Notifications from macOS. Without your permission only our panel tells the news.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    var opened: () -> Void = {}  // you clicked a notification
    var changed: () -> Void = {}  // you allowed them or not
    private(set) var isBlocked = true  // until macOS says that you allow them
    private var center: UNUserNotificationCenter { .current() }

    func start() {
        center.delegate = self
        // macOS asks you once, the first time
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] allowed, error in
            Log.note(
                "notifications: \(allowed ? "allowed" : "not allowed")\(error.map { ", \($0.localizedDescription)" } ?? "")"
            )
            self?.look()
        }
    }

    func look() {
        center.getNotificationSettings { [weak self] now in
            DispatchQueue.main.async {
                let blocked = now.authorizationStatus != .authorized  // also while you have not answered macOS yet
                if let self, blocked != self.isBlocked {
                    self.isBlocked = blocked
                    self.changed()
                }
            }
        }
    }

    func tell(_ story: Story) {
        let note = UNMutableNotificationContent()
        note.title = story.title
        note.body = story.text
        note.sound = .default
        center.add(UNNotificationRequest(identifier: story.id, content: note, trigger: nil)) { error in
            if let error { Log.note("notification: \(error.localizedDescription)") }
        }
    }

    func clear() { center.removeAllDeliveredNotifications() }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler done: @escaping () -> Void
    ) {
        DispatchQueue.main.async {
            self.opened()
            done()
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent n: UNNotification,
        withCompletionHandler show: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        show([.banner, .list, .sound])
    }
}
