import Foundation

/// Starts and stops login items. The real one asks macOS (launchd); a stand-in home starts the programs directly.
protocol Starter {
    func isLoaded(_ label: String) -> Bool
    func start(_ label: String, item: String) throws
    func stop(_ label: String) throws
}

struct Launchd: Starter {
    var tool = "/bin/launchctl"
    private var domain: String { "gui/\(getuid())" }

    func isLoaded(_ label: String) -> Bool { run(tool, ["print", "\(domain)/\(label)"]).status == 0 }

    func start(_ label: String, item: String) throws {
        if isLoaded(label) { try stop(label) }
        var last = (status: Int32(0), output: "")
        for _ in 0..<6 {  // right after a stop, macOS can need a moment
            last = run(tool, ["bootstrap", domain, item])
            if last.status == 0 { return }
            usleep(400_000)
        }
        throw Trouble(
            "macOS did not start the helper (\(last.output.trimmingCharacters(in: .whitespacesAndNewlines))). Check that Petit Boost is allowed under System Settings > General > Login Items & Extensions."
        )
    }

    func stop(_ label: String) throws {
        guard isLoaded(label) else { return }
        run(tool, ["bootout", "\(domain)/\(label)"])
        for _ in 0..<50 {
            if !isLoaded(label) { return }
            usleep(200_000)
        }
        throw Trouble("macOS did not stop \(label).")
    }
}

/// For a stand-in home: no launchd, the programs named in the login item are started and stopped directly.
struct Direct: Starter {
    let places: Places

    private func program(_ item: String) -> [String] {
        (NSDictionary(contentsOfFile: item)?["ProgramArguments"] as? [String]) ?? []
    }
    private func item(_ label: String) -> String { places.loginItems + "/\(label).plist" }
    private func pids(_ label: String) -> [pid_t] {
        guard let path = program(item(label)).first.flatMap(realPath), path.hasPrefix(places.home + "/") else {
            return []
        }
        return Playing.everyone().filter { Playing.path($0) == path }
    }

    func isLoaded(_ label: String) -> Bool { !pids(label).isEmpty }

    func start(_ label: String, item: String) throws {
        try stop(label)
        let command = program(item)
        guard let path = command.first, path.hasPrefix(places.home + "/") else {
            throw Trouble("The login item is not usable.")
        }
        _ = try startDetached(command)
    }

    func stop(_ label: String) throws {
        let list = pids(label)
        list.forEach { kill($0, SIGTERM) }
        for _ in 0..<100 {
            if pids(label).isEmpty { return }
            list.forEach { waitpid($0, nil, WNOHANG) }
            usleep(50_000)
        }
        throw Trouble("\(label) did not stop.")
    }
}

/// The background part as seen from outside: it holds a lock for as long as it runs, so nothing stale can fool us.
struct Background {
    let places: Places
    let starter: Starter

    init(_ places: Places, starter: Starter? = nil) {
        self.places = places
        self.starter = starter ?? (places.practice ? Direct(places: places) : Launchd())
    }

    var isSetUp: Bool { FileManager.default.fileExists(atPath: places.loginItem) }

    /// Process number and build of the running background part, or nil.
    func running() -> (pid: pid_t, build: String)? { Background.holder(of: places.agentLock) }

    /// The program that holds a lock, as it wrote itself down there. The helper for the item names has one of its own.
    static func holder(of lock: String) -> (pid: pid_t, build: String)? {
        guard let f = openFile(lock, O_RDWR | O_CLOEXEC) else { return nil }
        defer { close(f) }
        if flock(f, LOCK_EX | LOCK_NB) == 0 { return nil }  // nobody holds it
        var b = [UInt8](repeating: 0, count: 200)
        let n = pread(f, &b, 200, 0)
        let words =
            String(decoding: b.prefix(max(0, n)), as: UTF8.self).split(separator: "\n").first?.split(separator: " ")
            ?? []
        guard words.count == 2, let pid = pid_t(words[0]) else { return nil }  // it is just starting
        return (pid, String(words[1]))
    }

    /// Called by the background part itself. Returns nil when another one is already running. From outside it does not
    /// count as running before `announce` is called.
    func claim() -> Int32? {
        try? makeFolder(places.support)
        return Background.claim(places.agentLock)
    }

    static func claim(_ lock: String) -> Int32? {
        guard let f = openFile(lock, O_RDWR | O_CREAT | O_CLOEXEC, 0o644) else { return nil }
        for _ in 0..<40 {  // the one before us may still be on its way out
            // kept open until the program ends
            if flock(f, LOCK_EX | LOCK_NB) == 0 {
                ftruncate(f, 0)
                return f
            }
            usleep(50_000)
        }
        close(f)
        return nil
    }

    static func announce(_ lock: Int32, build: String) {
        let line = Array("\(getpid()) \(build)\n".utf8)
        _ = pwrite(lock, line, line.count, 0)
    }

    /// The login item. It starts the background part at login and again if it should ever crash.
    func loginItem(for package: Package) throws -> Data {
        var command = [package.background, "--agent"]
        if places.practice { command += ["--home", places.home] }
        let item: [String: Any] = [
            "Label": Known.label,
            "ProgramArguments": command,
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
            "AssociatedBundleIdentifiers": [Known.label],
        ]
        return try PropertyListSerialization.data(fromPropertyList: item, format: .xml, options: 0)
    }

    /// Without a package the login item stays as it is, to go on with the version from before.
    func start(_ package: Package? = nil) throws {
        try makeFolder(places.loginItems)
        let item = try package.map(loginItem)
        if let item, FileManager.default.contents(atPath: places.loginItem) != item {
            do { try item.write(to: URL(fileURLWithPath: places.loginItem), options: .atomic) } catch {
                throw Trouble("The login item could not be saved (\(error.localizedDescription))")
            }
        }
        chmod(places.loginItem, 0o644)  // macOS refuses login items that others may change
        // nor, since macOS 27, does it load one that is marked as a download
        removexattr(places.loginItem, "com.apple.quarantine", 0)
        try starter.start(Known.label, item: places.loginItem)
        for _ in 0..<100 {  // up to 10 seconds
            if let r = running(), r.build == package?.build ?? r.build { return }
            usleep(100_000)
        }
        throw Trouble(
            "The helper did not start. Check that Petit Boost is allowed under System Settings > General > Login Items & Extensions."
        )
    }

    func stop() throws {
        try starter.stop(Known.label)
        for _ in 0..<100 where running() != nil { usleep(20_000) }  // an ending program lets go of its lock last
    }
}
