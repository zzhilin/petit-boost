import Foundation

/// The game remembers the number of the display it opens on: 0 is the main one. When displays come and go during play
/// that number can change. It lives in Wine's registry file, which Wine's server reads at the start and writes back at
/// the end, so it is only corrected while neither the game nor that server runs.
struct SavedDisplay {
    static let file = "user.reg", section = #"[Software\\miHoYo\\PetitPlanet]"#, name = "UnitySelectMonitor_h17969598"
    private static let new = ".petitboost-registry"

    let places: Places
    var playing: () -> Bool
    var step: (String) throws -> Void = { _ in }

    init(_ places: Places) {
        self.places = places
        playing = { !Playing(places).isIdle }
    }

    enum Outcome: Equatable {
        case fine
        case corrected(from: UInt32)
        case absent, waiting
    }

    /// Finds the eight digits of the value in the text of the registry file.
    static func find(in data: Data) -> (digits: Range<Int>, value: UInt32)? {
        data.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> (Range<Int>, UInt32)? in
            // upper and lower case count as the same, as in Windows
            func same(_ at: Int, _ text: [UInt8], _ end: Int) -> Bool {
                guard at + text.count <= end else { return false }
                for i in 0..<text.count {
                    let x = b[at + i]
                    let y = text[i]
                    if x != y, !((65...90).contains(x & 0xdf) && x & 0xdf == y & 0xdf) { return false }
                }
                return true
            }
            let head = Array(section.utf8)
            let entry = Array("\"\(name)\"=dword:".utf8)
            var at = 0
            var inside = false
            while at < b.count {
                let end = b[at...].firstIndex(of: 10) ?? b.count
                if b[at] == UInt8(ascii: "[") {
                    if inside { return nil }
                    inside = same(at, head, end)
                } else if inside, same(at, entry, end) {
                    let from = at + entry.count
                    let to = from + 8
                    guard to <= end, to == end || b[to] == 13,
                        let value = UInt32(String(decoding: b[from..<to], as: UTF8.self), radix: 16)
                    else { return nil }
                    return (from..<to, value)
                }
                at = end + 1
            }
            return nil
        }
    }

    /// For people: display 1 is the main one. The file can hold any number, so don't count up from the largest.
    static func name(_ number: UInt32) -> String {
        number < 100 ? "display \(number + 1)" : "a display that does not exist"
    }

    /// The saved number, or nil when the game has not saved one yet.
    func number() -> UInt32? {
        Folder(places.windowsFolder)?.contents(SavedDisplay.file).flatMap { SavedDisplay.find(in: $0)?.value }
    }

    /// Sets the number back to the main display. Only those eight digits change; the file before the change is kept
    /// once.
    @discardableResult func correct() throws -> Outcome {
        guard let folder = Folder(places.windowsFolder) else { return .absent }
        if playing() { return .waiting }
        folder.remove(SavedDisplay.new)
        guard let before = folder.info(SavedDisplay.file), var text = folder.contents(SavedDisplay.file),
            let found = SavedDisplay.find(in: text)
        else { return .absent }
        if found.value == 0 { return .fine }

        try makeFolder(places.support)
        guard let ours = Folder(places.support) else {
            throw Trouble("Petit Boost can't open \(tilde(places.support)).")
        }
        ours.remove(SavedDisplay.new)
        try ours.write(text, as: SavedDisplay.new, mode: 0o600)
        try ours.move(SavedDisplay.new, onto: "user.reg before the last correction")
        try step("old file kept")

        text.replaceSubrange(found.digits, with: Data(repeating: UInt8(ascii: "0"), count: 8))
        try folder.write(text, as: SavedDisplay.new, mode: before.mode & 0o7777)
        try step("new file written")
        // Petit Mac writes this file as well, for example when a setting is changed. If it just did, leave its version
        // alone.
        if playing() {
            folder.remove(SavedDisplay.new)
            return .waiting
        }
        guard folder.info(SavedDisplay.file) == before else {
            folder.remove(SavedDisplay.new)
            throw Trouble("Petit Mac was changing the same file. Petit Boost will try again.")
        }
        try folder.move(SavedDisplay.new, onto: SavedDisplay.file)
        return .corrected(from: found.value)
    }
}
