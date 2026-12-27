import Foundation

/// Looks at which programs run. It only reads the list that `ps` shows as well.
struct Playing {
    let wine: [pid_t]  // every program of Petit Mac's Wine folder, the game included
    let game: pid_t?  // the game, or before it is there the program that starts it
    // only the game. Petit Mac starts it with steam.exe, which is there two seconds earlier and stays until the game
    // has ended
    let itself: pid_t?

    var isIdle: Bool { wine.isEmpty }

    init(_ places: Places) {
        let folder = (realPath(places.runtime) ?? places.runtime) + "/"
        var found: [pid_t] = []
        var itself: pid_t?
        var starter: pid_t?
        for pid in Playing.everyone() {
            guard let path = Playing.path(pid) else {
                // The file is gone, for example because Petit Mac replaced Wine while it ran. Its name still tells.
                // What it was started as tells it from the Wine of another app.
                if !places.practice, let n = Playing.name(pid), n == "wine" || n == "wineserver",
                    Playing.origin(pid).map({ !$0.hasPrefix("/") || $0.contains("/PetitMac/") }) ?? true
                {
                    found.append(pid)
                }
                continue
            }
            guard path.hasPrefix(folder) else { continue }
            found.append(pid)
            // A helper that starts the game has the game's path behind its own name, so the first program on the line
            // counts more.
            let programs = Playing.arguments(pid).map { $0.lowercased() }.filter { $0.hasSuffix(".exe") }.map {
                $0.hasSuffix(Known.game.lowercased())
            }
            if programs.first == true { itself = pid } else if starter == nil, programs.contains(true) { starter = pid }
        }
        wine = found
        game = itself ?? starter
        self.itself = itself
    }

    static func everyone() -> [pid_t] {
        var list = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 200)
        let n = proc_listallpids(&list, Int32(list.count * MemoryLayout<pid_t>.size))
        return n > 0 ? Array(list.prefix(Int(n))) : []
    }

    static func path(_ pid: pid_t) -> String? {
        var b = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &b, UInt32(b.count)) > 0 ? String(cString: b) : nil
    }

    private static func basics(_ pid: pid_t) -> proc_bsdinfo? {
        var i = proc_bsdinfo()
        let n = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &i, n) == n ? i : nil
    }

    static func name(_ pid: pid_t) -> String? {
        guard var i = basics(pid), i.pbi_uid == getuid() else { return nil }
        return withUnsafeBytes(of: &i.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    static func started(_ pid: pid_t) -> Date? {
        basics(pid).map { Date(timeIntervalSince1970: Double($0.pbi_start_tvsec) + Double($0.pbi_start_tvusec) / 1e6) }
    }

    /// The path a program was started with. macOS keeps it, also when the file is gone.
    static func origin(_ pid: pid_t) -> String? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var b = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &b, &size, nil, 0) == 0, size > 4 else { return nil }
        return String(decoding: b[4..<size].prefix { $0 != 0 }, as: UTF8.self)
    }

    static func arguments(_ pid: pid_t) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var b = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &b, &size, nil, 0) == 0, size > 4 else { return [] }
        let count = b.withUnsafeBytes { Int($0.load(as: Int32.self)) }
        var at = 4
        var out: [String] = []
        while at < size, b[at] != 0 { at += 1 }  // path of the program
        while at < size, b[at] == 0 { at += 1 }
        while out.count < count, at < size {
            let end = b[at..<size].firstIndex(of: 0) ?? size
            out.append(String(decoding: b[at..<end], as: UTF8.self))
            at = end + 1
        }
        return out
    }
}

/// Runs a command-line tool and waits for it, but never longer than `limit` seconds.
@discardableResult
func run(_ tool: String, _ arguments: [String], environment: [String: String]? = nil, limit: Double = 15) -> (
    status: Int32, output: String
) {
    let p = Process()
    let pipe = Pipe()
    let done = DispatchSemaphore(value: 0)
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = arguments
    if let environment { p.environment = environment }
    p.standardOutput = pipe
    p.standardError = pipe
    p.standardInput = FileHandle.nullDevice
    p.terminationHandler = { _ in done.signal() }
    var output = Data()
    let reader = DispatchQueue(label: "output")
    do { try p.run() } catch { return (-1, error.localizedDescription) }
    try? pipe.fileHandleForWriting.close()
    reader.async { output = pipe.fileHandleForReading.readDataToEndOfFile() }
    if done.wait(timeout: .now() + limit) == .timedOut {
        p.terminate()
        return (-2, "\(tool) took too long")
    }
    return (p.terminationStatus, reader.sync { String(decoding: output, as: UTF8.self) })
}

/// Starts a program that goes on by itself, independent of us.
func startDetached(_ arguments: [String], name: String? = nil) throws -> pid_t {
    var attributes: posix_spawnattr_t?
    var files: posix_spawn_file_actions_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    // A thread of ours may have signals blocked or ignored. The new program must not inherit that, or it could not be
    // stopped.
    var none = sigset_t()
    var all = sigset_t()
    sigemptyset(&none)
    sigfillset(&all)
    posix_spawnattr_setsigmask(&attributes, &none)
    posix_spawnattr_setsigdefault(&attributes, &all)
    posix_spawnattr_setflags(
        &attributes,
        Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
    posix_spawn_file_actions_init(&files)
    defer { posix_spawn_file_actions_destroy(&files) }
    for f in 0...2 as ClosedRange<Int32> { posix_spawn_file_actions_addopen(&files, f, "/dev/null", O_RDWR, 0) }
    var argv: [UnsafeMutablePointer<CChar>?] =
        ([name ?? arguments[0]] + arguments.dropFirst()).map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    var pid: pid_t = 0
    let code = posix_spawn(&pid, arguments[0], &files, &attributes, &argv, environ)
    guard code == 0 else { throw Trouble("\(tilde(arguments[0])) could not be started (\(reason(code))).") }
    return pid
}
