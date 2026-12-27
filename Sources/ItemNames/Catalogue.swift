import Compression
import Foundation

/// The items we know, from Resources/names.bin. Tools/ItemData/pack.swift says how that file is built.
final class Catalogue {
    enum Kind: Int {
        case furniture = 0
        case clothes, food, other, plant
    }

    /// Every item is known by its Chinese name, whatever the language of the game: the pictures, the colours of the
    /// flowers and the amounts you had belong to that. `shown` has what is written over the game.
    let names: [String], kinds: [Kind]
    // the colour of its disc in the bag, 0...3 (white, blue, purple, gold), or -1 when we don't know it
    let quality: [Int]
    let unnamed: Set<Int>  // these look exactly like another item, so nobody can say which of them it is
    let pinyin: [String]  // "xiang ri kui"
    let digit: [Int]  // what the pictures in `digits` are
    let tints: [String: UInt32]  // the colour of a bud or a flower that still grows, 0xrrggbb
    private let data: Data, start: Int, blocks: [String: (at: Int, shape: [Int])], ends: [Int]
    private(set) var language = Language.chinese
    private var said: [String: String] = [:]  // the names in that language, by the Chinese ones. Empty for Chinese

    /// The numbers of one block. They live as long as the catalogue.
    struct Block {
        let shape: [Int], bytes: UnsafePointer<UInt8>
        var count: Int { shape[0] }
        var each: Int { shape.dropFirst().reduce(1, *) }
    }
    func block(_ name: String) -> Block {
        let b = blocks[name]!
        // mapped, so it does not move
        return data.withUnsafeBytes {
            Block(shape: b.shape, bytes: $0.baseAddress!.assumingMemoryBound(to: UInt8.self) + start + b.at)
        }
    }

    /// An item's picture has side x side fields with four values each, 0...63: blue, green, red (already times the
    /// cover) and cover.
    static let side = 53, pictureBytes = side * side * 4
    /// Unpacks one of them, in 6 millionths of a second. `scratch` has
    /// compression_decode_scratch_buffer_size(COMPRESSION_LZFSE) bytes.
    func unpack(_ item: Int, into out: UnsafeMutablePointer<UInt8>, _ scratch: UnsafeMutableRawPointer) {
        let from = item == 0 ? 0 : ends[item - 1]
        let packed = block("pictures").bytes + from
        let n = compression_decode_buffer(
            out, Catalogue.pictureBytes, packed, ends[item] - from, scratch, COMPRESSION_LZFSE)
        // never seen; an empty picture fits nothing
        if n < Catalogue.pictureBytes { memset(out + n, 0, Catalogue.pictureBytes - n) }
    }

    init?(file: String) {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: file), options: .alwaysMapped), d.count > 12,
            d.prefix(8) == Data("PBNAMES1".utf8)
        else { return nil }
        let length = Int(d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self) })
        guard 12 + length <= d.count,
            let list = try? JSONSerialization.jsonObject(with: d.subdata(in: 12..<12 + length)) as? [String: Any],
            list["version"] as? Int == 2,
            let n = list["names"] as? [String], let k = list["kinds"] as? [Int], let q = list["quality"] as? [Int],
            let p = list["pinyin"] as? [String], let e = list["ends"] as? [Int], let u = list["unnamed"] as? [Int],
            let f = list["flowers"] as? [String], let c = list["digits"] as? [Int],
            let b = list["blocks"] as? [String: [String: Any]],
            [k.count, q.count, p.count, e.count].allSatisfy({ $0 == n.count })
        else { return nil }
        var places: [String: (at: Int, shape: [Int])] = [:]
        for (name, v) in b {
            guard let at = v["at"] as? Int, let shape = v["shape"] as? [Int], at >= 0,
                12 + length + at + shape.reduce(1, *) <= d.count
            else { return nil }
            places[name] = (at, shape)
        }
        guard places["pictures"]?.shape == [e.last ?? 0], zip([0] + e, e).allSatisfy({ $0 < $1 }),
            places["digits"]?.shape == [c.count, 12, 8]
        else { return nil }
        data = d
        start = 12 + length
        blocks = places
        ends = e
        names = n
        kinds = k.map { Kind(rawValue: $0) ?? .other }
        quality = q
        pinyin = p
        unnamed = Set(u)
        digit = c
        tints = Dictionary(
            uniqueKeysWithValues: f.compactMap { name in
                Catalogue.colours.first { name.hasPrefix($0.0) }.map { (name, $0.1) }
            })
    }

    // MARK: the languages

    /// The other languages that the file has names for. A block "names-en" has one line for each item, an empty one when
    /// nobody knows that name.
    var languages: [Language] { Language.allCases.filter { $0 == .chinese || blocks["names-" + $0.rawValue] != nil } }

    /// From now on names are shown in this language. What has no name in it gets the English one. Before anything else
    /// uses the catalogue.
    func speak(_ new: Language) {
        language = new
        said = [:]
        guard new != .chinese else { return }
        for l in [Language.english, new] {
            guard blocks["names-" + l.rawValue] != nil else { continue }
            let b = block("names-" + l.rawValue)
            let lines = String(decoding: UnsafeBufferPointer(start: b.bytes, count: b.count), as: UTF8.self)
                .split(separator: "\n", omittingEmptySubsequences: false)
            guard lines.count >= names.count else { continue }
            for (name, line) in zip(names, lines) where !line.isEmpty { said[name] = String(line) }
        }
    }

    /// The name to write for an item, or for its card. nil when nobody knows it in this language.
    func shown(_ name: String) -> String? {
        if language == .chinese { return name }
        return said[name.hasPrefix(Catalogue.card) ? String(name.dropFirst(Catalogue.card.count)) : name]
    }
    /// In front of the name of an item whose card is meant, not the item itself.
    static let card = "创想卡·"

    /// The item that a text of the game means, by its Chinese name. Only if it is certain.
    func item(called text: String) -> String? {
        if language == .chinese { return Shop.item(text, names) }
        func plain(_ text: String) -> String {
            language.isDense ? Shop.plain(Catalogue.plain(text)) : Catalogue.plain(text)
        }
        let key = plain(text)
        var fit = said.filter { plain($0.value) == key }
        if fit.count > 1 { fit = fit.filter { $0.value == text } }
        return !key.isEmpty && fit.count == 1 ? fit.first!.key : nil
    }
    /// Without what is often read or typed in another way: capital letters, accents, spaces and signs.
    static func plain(_ text: String) -> String {
        var plain = ""
        for c in text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .unicodeScalars
        {
            switch c {
            case "×": plain += "x"
            case "ı": plain += "i"
            case "đ": plain += "d"
            case "ß": plain += "ss"
            default:
                if CharacterSet.alphanumerics.contains(c) || c.properties.isAlphabetic {
                    plain.unicodeScalars.append(c)
                }
            }
        }
        return plain
    }

    // MARK: the search

    /// Whether what somebody typed fits the item with this Chinese name. In Chinese also the way it is spoken counts.
    func fits(_ name: String, _ pinyin: String, _ typed: String) -> Bool {
        if language == .chinese { return Catalogue.matches(name, pinyin, typed) }
        guard let shown = shown(name) else { return false }
        if language == .traditional, Catalogue.matches(shown, pinyin, typed) { return true }
        // every word that was typed, in any order
        let all = Catalogue.plain(shown)
        let words = typed.split(separator: " ").map { Catalogue.plain(String($0)) }.filter { !$0.isEmpty }
        return !words.isEmpty && words.allSatisfy(all.contains)
    }

    /// Whether what somebody typed fits this item: a part of its name, or of the way it is spoken, or its first letters
    /// ("xrk").
    func matches(_ item: Int, _ typed: String) -> Bool { Catalogue.matches(names[item], pinyin[item], typed) }
    static func matches(_ name: String, _ pinyin: String, _ typed: String) -> Bool {
        let t = typed.trimmingCharacters(in: .whitespaces).lowercased()
        guard !t.isEmpty else { return false }
        if name.lowercased().contains(t) { return true }
        guard t.allSatisfy({ $0.isASCII }) else { return false }
        let words = pinyin.split(separator: " ")
        let letters = t.filter { $0 != " " && $0 != "'" }
        guard !letters.isEmpty else { return false }
        // From the start of a syllable on: as they are written, or only their first letters.
        for i in words.indices
        where words[i...].joined().hasPrefix(letters)
            || letters.count > 1 && String(words[i...].compactMap(\.first)).hasPrefix(letters)
        { return true }
        return false
    }

    /// The colours in the names of flowers: MaaPetit, client/src/utils/flowerHybrid.ts (AGPL-3.0), as in PetitLabels'
    /// collection_view.py. The longer ones first, because some begin like a shorter one.
    private static let colours: [(String, UInt32)] = [
        ("紫罗兰", 0x8458c9), ("堇紫", 0x5a3f9c), ("奶桃", 0xf7b6a8), ("奶黄", 0xf7e7a8), ("嫣夜", 0x504282), ("嫣紫", 0xa855c9),
        ("嫣红", 0xd63e78), ("宝蓝", 0x4c96e6),
        ("寒霜", 0xdceeff), ("摇蓝", 0x4c96e6), ("星什", 0x2f3d73), ("星漫", 0x7aa7f5), ("朝颜", 0xa873ce), ("浅粉", 0xf49a96),
        ("浅紫", 0xd9c2ee), ("浅蓝", 0x88c9f9),
        ("淡粉", 0xf8bdd0), ("淡蓝", 0x88c9f9), ("灿黄", 0xf4b728), ("炽橙", 0xf27830), ("炽金", 0xe89d22), ("炽霞", 0xe86652),
        ("玉金", 0xb4c964), ("瑰茶", 0xa84d3a),
        ("紫霞", 0xa478c4), ("绮霞", 0xe86652), ("绯粉", 0xe35d8a), ("蓝白", 0x7cb5f2), ("雀黄", 0xf7df65), ("雾绒", 0x2b2633),
        ("霞粉", 0xf07fa4), ("青夏", 0x9ad85c),
        ("香槟", 0xead2a8), ("鹅黄", 0xf4e684), ("黑绒", 0x2b2633), ("橘", 0xee8833), ("橙", 0xee8833), ("白", 0xf4f6f9),
        ("粉", 0xf398b8), ("紫", 0x8458c9),
        ("红", 0xdc4545), ("绿", 0x4aa865), ("蓝", 0x4b8be8), ("青", 0x3cb8a8), ("黄", 0xf5d24e),
    ]
}
