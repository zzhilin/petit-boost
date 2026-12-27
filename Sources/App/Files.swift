import CryptoKit
import Foundation

/// A problem told in plain words.
struct Trouble: LocalizedError, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
    /// The code comes first so that it is read before anything else can change it.
    init(_ code: Int32, _ text: String) { description = "\(text) (\(reason(code)))." }
    var errorDescription: String? { description }
}

func reason(_ code: Int32) -> String { String(cString: strerror(code)) }

func realPath(_ path: String) -> String? {
    guard let p = realpath(path, nil) else { return nil }
    defer { free(p) }
    return String(cString: p)
}

func openFile(_ path: String, _ flags: Int32, _ mode: mode_t = 0) -> Int32? {
    let f = open(path, flags, mode)
    return f < 0 ? nil : f
}

func makeFolder(_ path: String) throws {
    do { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) } catch {
        throw Trouble("The folder \(tilde(path)) could not be made (\(error.localizedDescription))")
    }
}

/// Shortens a path for people to read.
func tilde(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

func hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

/// What identifies one version of a file. Used to notice that somebody else changed it in the meantime.
struct FileInfo: Hashable {
    let device: dev_t, inode: ino_t, size: Int64, mode: mode_t, modified: Int64, changed: Int64
    init(_ s: stat) {
        device = s.st_dev
        inode = s.st_ino
        size = s.st_size
        mode = s.st_mode
        modified = Int64(s.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(s.st_mtimespec.tv_nsec)
        changed = Int64(s.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(s.st_ctimespec.tv_nsec)
    }
    var isFile: Bool { mode & S_IFMT == S_IFREG }
    /// Moving a file changes only its `changed` time, so that one is left out here.
    func isSame(as other: FileInfo) -> Bool {
        device == other.device && inode == other.inode && size == other.size && modified == other.modified
    }
}

/// A folder that is held open. All work then happens in that very folder, even if Petit Mac moves it away and puts a
/// new one in its place at the same moment.
final class Folder {
    let path: String
    private let fd: Int32

    init?(_ path: String) {
        self.path = path
        fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if fd < 0 { return nil }
    }

    deinit { if fd >= 0 { close(fd) } }

    func info(_ name: String) -> FileInfo? {
        var s = stat()
        return fstatat(fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0 ? FileInfo(s) : nil
    }

    /// Opens a file for reading and hands it to `body`; nil when it can't be opened.
    func reading<T>(_ name: String, _ body: (Int32) throws -> T?) rethrows -> T? {
        let f = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard f >= 0 else { return nil }
        defer { close(f) }
        return try body(f)
    }

    func contents(_ name: String, limit: Int64 = 64 << 20) -> Data? {
        guard let i = info(name), i.isFile, i.size <= limit else { return nil }
        return reading(name) { f in
            var data = Data(count: Int(i.size))
            var done = 0
            let ok = data.withUnsafeMutableBytes { b in
                while done < b.count {
                    let n = pread(f, b.baseAddress! + done, b.count - done, off_t(done))
                    if n <= 0 {
                        if n < 0, errno == EINTR { continue }
                        return false
                    }
                    done += n
                }
                return true
            }
            return ok ? data : nil
        }
    }

    /// Writes a new file completely onto the disk. The name must not exist yet.
    func write(_ data: Data, as name: String, mode: mode_t) throws {
        let f = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode)
        guard f >= 0 else { throw Trouble(errno, "Petit Boost can't write to \(tilde(path))") }
        defer { close(f) }
        fchmod(f, mode)
        try data.withUnsafeBytes { b in
            var done = 0
            while done < b.count {
                let n = Darwin.write(f, b.baseAddress! + done, b.count - done)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw Trouble(errno, "Writing to \(tilde(path)) failed")
                }
                done += n
            }
        }
        if fcntl(f, F_FULLFSYNC) != 0 { fsync(f) }
    }

    /// Copies an open file to a new name in this folder, without using extra space where the disk can do that.
    func copy(from source: Int32, to name: String) throws {
        if fclonefileat(source, fd, name, 0) != 0 {
            guard errno == ENOTSUP || errno == EXDEV || errno == EINVAL else {
                throw Trouble(errno, "Petit Boost can't write to \(tilde(path))")
            }
            let f = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o755)
            guard f >= 0 else { throw Trouble(errno, "Petit Boost can't write to \(tilde(path))") }
            defer { close(f) }
            guard fcopyfile(source, f, nil, copyfile_flags_t(COPYFILE_ALL)) == 0 else {
                throw Trouble(errno, "Copying to \(tilde(path)) failed")
            }
        }
        let f = openat(fd, name, O_RDONLY | O_CLOEXEC)
        if f >= 0 {
            if fcntl(f, F_FULLFSYNC) != 0 { fsync(f) }
            close(f)
        }
    }

    func copy(_ name: String, to folder: Folder, as newName: String) throws {
        guard try reading(name, { try folder.copy(from: $0, to: newName) }) != nil else {
            throw Trouble(errno, "\(tilde(path))/\(name) can't be read")
        }
    }

    /// Moves a file onto another name in one step; what was there before is gone.
    func move(_ from: String, onto to: String) throws {
        guard renameat(fd, from, fd, to) == 0 else {
            throw Trouble(errno, "Petit Boost can't change files in \(tilde(path))")
        }
        sync()
    }

    /// Moves a file to a name that must be free.
    func move(_ from: String, toFree to: String) throws {
        guard renameatx_np(fd, from, fd, to, UInt32(RENAME_EXCL)) == 0 else {
            throw Trouble(errno, "Petit Boost can't change files in \(tilde(path))")
        }
        sync()
    }

    /// Lets two files trade names in one step.
    func swap(_ a: String, _ b: String) throws {
        guard renameatx_np(fd, a, fd, b, UInt32(RENAME_SWAP)) == 0 else {
            throw Trouble(errno, "Petit Boost can't change files in \(tilde(path))")
        }
        sync()
    }

    @discardableResult func remove(_ name: String) -> Bool { unlinkat(fd, name, 0) == 0 }
    var isWritable: Bool { faccessat(fd, ".", W_OK, 0) == 0 }
    func sync() { fsync(fd) }

    private static var known: [FileInfo: String] = [:]
    private static let knownLock = NSLock()

    /// The checksum of a file. Remembered as long as the file stays the same, so looking again costs nothing.
    func sha256(_ name: String) -> String? {
        guard let i = info(name), i.isFile else { return nil }
        if let done = Folder.knownLock.withLock({ Folder.known[i] }) { return done }
        let sum: String? = reading(name) { f in
            var hasher = SHA256()
            var at: off_t = 0
            let size = 4 << 20
            let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 16384)
            defer { buffer.deallocate() }
            while true {
                let n = pread(f, buffer.baseAddress, size, at)
                if n < 0 {
                    if errno == EINTR { continue }
                    return nil
                }
                if n == 0 { break }
                hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer[0..<n]))
                at += off_t(n)
            }
            return at == i.size ? hasher.finalize().map { String(format: "%02x", $0) }.joined() : nil
        }
        if let sum, info(name) == i { Folder.knownLock.withLock { Folder.known[i] = sum } }
        return sum
    }
}

/// Keeps two copies of this program from changing files at the same time.
final class Guard {
    private var fd: Int32
    private init(_ fd: Int32) { self.fd = fd }
    deinit { release() }

    /// Always called by hand, because Swift may keep the object, and with it the lock, longer than expected.
    func release() {
        if fd >= 0 {
            close(fd)
            fd = -1
        }
    }

    /// Takes the lock. Gives up when somebody else keeps it for longer than `patience` seconds.
    static func take(_ places: Places, patience: Double = 10) throws -> Guard {
        try makeFolder(places.support)
        guard let f = openFile(places.support + "/lock", O_RDWR | O_CREAT | O_CLOEXEC, 0o644) else {
            throw Trouble(errno, "Petit Boost can't write to \(tilde(places.support))")
        }
        let end = Date().addingTimeInterval(patience)
        while flock(f, LOCK_EX | LOCK_NB) != 0 {
            if Date() > end {
                close(f)
                throw Trouble("Another part of Petit Boost is still working. Try again in a moment.")
            }
            usleep(50_000)
        }
        return Guard(f)
    }
}

/// What a look into a file shows. Only what is certain to be a cut-off or never written library counts as damaged:
/// a kind of file we have never seen is somebody's new version, not a broken one.
enum Library {
    case whole(loads: [String])
    case damaged, unfamiliar
}

/// Reads just enough of a library to tell whether all of it is there and which other libraries it loads.
func examineLibrary(_ f: Int32, size: Int64) -> Library {
    func bytes(_ at: Int64, _ n: Int) -> [UInt8]? {
        var b = [UInt8](repeating: 0, count: n)
        return pread(f, &b, n, at) == n ? b : nil
    }
    func u32(_ b: [UInt8], _ i: Int) -> Int {
        Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24
    }
    func u64(_ b: [UInt8], _ i: Int) -> UInt64 { UInt64(u32(b, i)) | UInt64(u32(b, i + 4)) << 32 }
    guard let start = bytes(0, Int(min(size, 4096))) else { return .unfamiliar }
    if start.allSatisfy({ $0 == 0 }) { return .damaged }  // empty, or never reached the disk before the power went
    guard start.count >= 4, u32(start, 0) == 0xfeed_facf else { return .unfamiliar }
    guard let head = bytes(0, 32) else { return .damaged }
    let count = u32(head, 16)
    let length = u32(head, 20)
    guard count > 0, length > 0, length < 1 << 20, Int64(32 + length) <= size, let commands = bytes(32, length) else {
        return .damaged
    }
    var at = 0
    var loads: [String] = []
    for _ in 0..<count {
        guard at + 8 <= length else { return .damaged }
        let kind = u32(commands, at)
        let n = u32(commands, at + 4)
        guard n >= 8, at + n <= length else { return .damaged }
        if kind == 0x19, n >= 72 {  // a stretch of the file that gets loaded: all of it must be there
            let start = u64(commands, at + 40)
            let part = u64(commands, at + 48)
            guard start <= UInt64(size), part <= UInt64(size) - start else { return .damaged }
        }
        if [0xc, 0x8000_0018, 0x8000_001f].contains(kind), n >= 24 {
            let s = u32(commands, at + 8)
            if s < n { loads.append(String(decoding: commands[(at + s)..<(at + n)].prefix { $0 != 0 }, as: UTF8.self)) }
        }
        at += n
    }
    return .whole(loads: loads)
}

/// Notes for looking things up later. Kept short.
enum Log {
    static var file: String?
    static var echo = false

    static func note(_ text: String) {
        if echo { print(text) }
        guard let file else { return }
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.dateFormat = "yyyy-MM-dd HH:mm:ss"
        // keep the newer half
        if let size = try? FileManager.default.attributesOfItem(atPath: file)[.size] as? Int, size > 200_000 {
            if let old = FileManager.default.contents(atPath: file) {
                try? old.suffix(100_000).write(to: URL(fileURLWithPath: file))
            }
        }
        guard let f = openFile(file, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o644) else { return }
        let line = Array("\(clock.string(from: Date())) \(text)\n".utf8)
        _ = Darwin.write(f, line, line.count)
        close(f)
    }
}
