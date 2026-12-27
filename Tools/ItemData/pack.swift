// Second step of making Resources/names.bin: swiftc -O pack.swift -o pack && ./pack <folder made by unpack.py>
// <names.bin>
//
// The file: 8 letters "PBNAMES1", the length of the list as 4 bytes, the list (JSON), then the numbers, each block
// starting at a multiple of 64. The list says what there is and where: "names", "kinds", "quality", "pinyin" and "ends"
// have one entry for each item, "blocks" has the numbers' places.
//   pictures [bytes]       each item's picture, packed on its own (LZFSE); "ends" says where in the block each one
//   ends. Unpacked 53 x 53 x 4: blue, green,
//                          red (already times the cover) and cover, 0...63. That is as large as most of the pictures
//                          are, and about as large as they are shown
//   digits   [234, 12, 8]  examples of the digits in the building list, "digits" says which is which
//   names-en, names-ja...  the names in the game's other languages: one line for each item, UTF-8, empty if nobody
//                          knows it
// "unnamed" are items that look exactly like another one: they are recognised, but nobody can say which of the two it
// is, so nothing is written on them.
import Compression
import CoreGraphics
import Foundation
import ImageIO

let folder = CommandLine.arguments[1] + "/"
let target = CommandLine.arguments[2]
func json(_ n: String) -> Any {
    try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: folder + n + ".json")))
}
func bin(_ n: String) -> [UInt8] { [UInt8](try! Data(contentsOf: URL(fileURLWithPath: folder + n + ".bin"))) }

/// A picture as blue, green, red (times the cover) and cover, 0...1.
struct Icon { var side: Int, v: [Float] }

func webp(_ data: ArraySlice<UInt8>) -> Icon? {
    guard let s = CGImageSourceCreateWithData(Data(data) as CFData, nil),
        let i = CGImageSourceCreateImageAtIndex(s, 0, nil), i.width == i.height
    else { return nil }
    let n = i.width
    var b = [UInt8](repeating: 0, count: n * n * 4)
    // its own colours, nothing converted
    let space = i.colorSpace?.model == .rgb ? i.colorSpace! : CGColorSpaceCreateDeviceRGB()
    guard
        let c = CGContext(
            data: &b, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return nil }
    c.interpolationQuality = .none
    c.draw(i, in: CGRect(x: 0, y: 0, width: n, height: n))
    return Icon(side: n, v: b.map { Float($0) / 255 })
}
func straight(_ b: ArraySlice<UInt8>, _ n: Int) -> Icon {
    let s = b.startIndex
    var v = [Float](repeating: 0, count: n * n * 4)
    for p in 0..<n * n {
        let a = Float(b[s + p * 4 + 3]) / 255
        for k in 0..<3 { v[p * 4 + k] = Float(b[s + p * 4 + k]) / 255 * a }
        v[p * 4 + 3] = a
    }
    return Icon(side: n, v: v)
}
/// The average over each of m x m fields, 0...63; a pixel on the border of two counts for both, as far as it lies in
/// them.
func shrink(_ i: Icon, _ m: Int) -> [UInt8] {
    let n = i.side
    let f = Double(n) / Double(m)
    var out = [UInt8](repeating: 0, count: m * m * 4)
    func parts(_ k: Int) -> [(Int, Double)] {
        let a = Double(k) * f
        let b = a + f
        return (Int(a)..<min(n, Int(ceil(b - 1e-9)))).map { ($0, min(b, Double($0 + 1)) - max(a, Double($0))) }
    }
    for y in 0..<m {
        for x in 0..<m {
            var t = [0.0, 0, 0, 0]
            for (j, h) in parts(y) {
                for (k, w) in parts(x) { for c in 0..<4 { t[c] += Double(i.v[(j * n + k) * 4 + c]) * h * w } }
            }
            // 64 steps are finer than what the game's picture tells
            for c in 0..<4 { out[(y * m + x) * 4 + c] = UInt8(max(0, min(63, (t[c] / f / f * 63).rounded()))) }
        }
    }
    return out
}
/// "xiang ri kui". Typed without spaces or as "xrk" it finds the sunflowers.
func pinyin(_ s: String) -> String {
    let m = NSMutableString(string: s.map { ("\u{4e00}"..."\u{9fff}").contains($0) ? " \($0) " : String($0) }.joined())
    CFStringTransform(m, nil, kCFStringTransformMandarinLatin, false)
    let v = NSMutableString(
        string: m.replacingOccurrences(of: "ü", with: "v").replacingOccurrences(
            of: "[ǖǘǚǜ]", with: "v", options: .regularExpression))
    CFStringTransform(v, nil, kCFStringTransformStripDiacritics, false)
    return (v as String).lowercased().split(separator: " ").joined(separator: " ")
}

let living = json("living") as! [String: Any]
let quality = json("quality") as! [String: [Any]]
let trees = ["银杏树", "杉树", "苹果树", "李树", "竹子（植物）", "禾夏花树", "塔法花树", "猴面包树", "龙血树", "芒果树", "牛油果树", "仙人掌", "迎客松"]
// These have no picture of their own yet: the wiki shows a rolled mat, a kite, or the seeds of another plant for them.
let placeholders: Set = ["庆祝花束", "友谊花束", "友谊花束2", "友谊花束3", "杂草种子", "星球树-树苗1"]
struct Item { var name: String, kind: Int, picture: [UInt8] }
var items: [Item] = []
var dropped: [String] = []
func add(_ name: String, _ kind: Int, _ icon: Icon?) {
    guard let icon, !placeholders.contains(name) else {
        dropped.append(name)
        return
    }
    items.append(Item(name: name, kind: kind, picture: shrink(icon, 53)))
}
// these have a picture of their own in the folder "corrections", which counts
let mended = Set(living["more"] as! [String])
let stream = bin("living")
let from = [0] + (living["ends"] as! [Int])
let section = living["section"] as! [Int]
for (i, n) in (living["names"] as! [String]).enumerated() {
    // 0 furniture, 1 clothes, 2 food, fish and picked flowers, 3 other items, 4 what stands in the ground
    let grows = trees.contains(n) || ["苞", "株", "苗", "丛"].contains { n.hasSuffix($0) }
    add(
        n, section[i] < 2 ? section[i] : grows ? 4 : 3,
        from[i + 1] > from[i] ? webp(stream[from[i]..<from[i + 1]]) : nil)
}
for n in ["ing", "dish"] {
    let about = json(n) as! [String: Any]
    let b = bin(n)
    let side = (about["shape"] as! [Int])[1]
    let one = side * side * 4
    for (i, name) in (about["names"] as! [String]).enumerated() {
        if mended.contains(name) {
            items[items.lastIndex { $0.name == name }!].kind = 2
            continue
        }
        add(name, 2, straight(b[i * one..<(i + 1) * one], side))
    }
}

// Items that look the same. If only one of them is in the list of prices (the other belongs to a story), or if one is
// the plain name of the others ("弧丽金龟" and "幸运的弧丽金龟"), it stands for all of them. Otherwise nobody can say which one it
// is: two or three become one item with all their names ("苹果树苗／李树苗"), and more stay without a name.
/// The averages over 6 x 6 fields, every third one. Some pictures are there twice in different sizes: they differ along
/// the edges, but these averages by no more than 1.3 (of 63). The next pairs, a white and a patterned pair of tights
/// for example, differ by 2.6.
func averages(_ v: [UInt8]) -> [Float] {
    var t = [Float](repeating: 0, count: 17 * 17 * 4)
    for y in 0..<17 {
        for x in 0..<17 {
            for j in 0..<6 {
                for i in 0..<6 {
                    let p = (min(52, y * 3 + j) * 53 + min(52, x * 3 + i)) * 4
                    for c in 0..<4 { t[(y * 17 + x) * 4 + c] += Float(v[p + c]) / 36 }
                }
            }
        }
    }
    return t
}
let rough = Dictionary(items.map { ($0.name, averages($0.picture)) }, uniquingKeysWith: { a, _ in a })
func same(_ a: Item, _ b: Item) -> Bool { zip(rough[a.name]!, rough[b.name]!).allSatisfy { abs($0 - $1) < 2 } }
// the last one: several names for one picture
var gone: Set<String> = []
var unnamed: Set<String> = []
var joined: [String: String] = [:]
for (i, a) in items.enumerated() where !gone.contains(a.name) && !unnamed.contains(a.name) {
    let alike = [a.name] + items[(i + 1)...].filter { same(a, $0) }.map(\.name)
    if alike.count == 1 { continue }
    let priced = alike.filter { quality[$0] != nil }
    if let real = priced.count == 1 ? priced[0] : alike.first(where: { n in alike.allSatisfy { $0.contains(n) } }) {
        gone.formUnion(alike.filter { $0 != real })
    } else if alike.count <= 3 {
        gone.formUnion(alike.dropFirst())
        joined[a.name] = alike.joined(separator: "／")
    } else {
        unnamed.formUnion(alike)
    }
    print(
        "the same picture:", alike.joined(separator: " "), "-",
        alike.first { !unnamed.contains($0) && !gone.contains($0) } ?? "no name", joined[a.name] ?? "")
}
items.removeAll { gone.contains($0.name) }
for i in items.indices { items[i].name = joined[items[i].name] ?? items[i].name }

/// LZFSE is the quickest to unpack: all pictures in 20 ms.
func packed(_ v: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: v.count * 2)
    var n = compression_encode_buffer(&out, out.count, v, v.count, nil, COMPRESSION_LZFSE)
    out.removeLast(out.count - n)
    var back = v
    n = compression_decode_buffer(&back, back.count, out, out.count, nil, COMPRESSION_LZFSE)
    precondition(n == v.count && back == v)
    return out
}
/// Clothes have a lighter outline in the bag than all other items. The app draws it half as strong where a picture ends
/// softly, so theirs get an edge that is hardly there: 1 of 63, two fields wide. Measured with four pieces that had no
/// name: all four fit much better (by 22, 18, 41 and 44 percent).
func soft(_ p: [UInt8]) -> [UInt8] {
    let n = 53
    var out = p
    for y in 0..<n {
        for x in 0..<n where p[(y * n + x) * 4 + 3] == 0 {
            near: for v in max(0, y - 2)...min(n - 1, y + 2) {
                for u in max(0, x - 2)...min(n - 1, x + 2)
                where (u - x) * (u - x) + (v - y) * (v - y) <= 5 && p[(v * n + u) * 4 + 3] > 0 {
                    out[(y * n + x) * 4 + 3] = 1
                    break near
                }
            }
        }
    }
    return out
}
// Not the tools that are filed under clothes, for example 缀绿捕虫网: they have to be told from the plain tool, which is not
// a piece of clothing.
let plain = items.filter { $0.kind == 3 && $0.name.count > 1 }.map(\.name)
for i in items.indices where items[i].kind == 1 && !plain.contains(where: { items[i].name.hasSuffix($0) }) {
    items[i].picture = soft(items[i].picture)
}
var pictures: [UInt8] = []
var ends: [Int] = []
for i in items {
    pictures += packed(i.picture)
    ends.append(pictures.count)
}
let flowers = (json("flower") as! [String: Any])["names"] as! [String]
let digits = json("digits") as! [String: Any]
let names = items.map(\.name)

var body = Data()
var blocks: [String: [String: Any]] = [:]
func block(_ name: String, _ shape: [Int], _ v: [UInt8]) {
    precondition(shape.reduce(1, *) == v.count, name)
    while body.count % 64 != 0 { body.append(0) }
    blocks[name] = ["at": body.count, "shape": shape]
    body.append(contentsOf: v)
}
block("pictures", [pictures.count], pictures)
block("digits", digits["shape"] as! [Int], bin("digits"))
/// The other languages. The first column of the table is the Chinese name, the first line has the languages' codes.
/// Several names for one picture stay together. If one of them is not known, none is: half of the answer would be wrong.
let table = try! String(contentsOfFile: folder + "translations.tsv", encoding: .utf8).split(separator: "\n").map {
    $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
}
let rows = Dictionary(table.dropFirst().map { ($0[0], $0) }, uniquingKeysWith: { a, _ in a })
for (k, code) in table[0].enumerated().dropFirst() {
    var known = 0
    let lines = names.map { name -> String in
        let parts = name.split(separator: "／").map { rows[String($0)]?[k] ?? "" }
        if parts.contains("") { return "" }
        known += 1
        return parts.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: " / ")
    }
    let text = [UInt8](lines.joined(separator: "\n").utf8)
    block("names-" + code, [text.count], text)
    print("names in \(code): \(known) of \(names.count)")
}
let list: [String: Any] = [
    "version": 2, "game": "1.0.0", "names": names, "kinds": items.map(\.kind),
    "quality": names.map { quality[$0]?[1] as? Int ?? -1 }, "pinyin": names.map(pinyin), "ends": ends,
    "unnamed": names.indices.filter { unnamed.contains(names[$0]) },
    "flowers": flowers.flatMap { [$0 + ($0.hasSuffix("冰凌花") ? "苞" : "花苞"), $0 + "株"] }, "digits": digits["digits"]!,
    "blocks": blocks,
]
var head = try! JSONSerialization.data(withJSONObject: list, options: [.sortedKeys])
while (12 + head.count) % 64 != 0 { head.append(32) }
var file = Data("PBNAMES1".utf8)
withUnsafeBytes(of: UInt32(head.count).littleEndian) { file.append(contentsOf: $0) }
file.append(head)
file.append(body)
try! file.write(to: URL(fileURLWithPath: target))
print(
    "\(names.count) items, \(Set(names).count) different names, kinds \((0...4).map { k in items.filter { $0.kind == k }.count }), \(unnamed.count) look like another one and stay without a name, \(file.count) bytes; left out: \(dropped + gone.sorted())"
)
