import Foundation
import ImageIO
import simd

/// Keeps a small picture of each item that stays without a name, so that the items that are missing in our list can be
/// added. Only the item's own field, at most 60 of them, in one file on this Mac. Used from one thread.
final class Unnamed {
    /// `look`: 12 x 12 colours, to know it again. `guess`: what it looks most like, and how sure that is.
    private struct Item: Codable {
        let list: String, guess: String, lead: Float, miss: Float, fits: Bool, look: Data, picture: Data
    }
    private struct Kept: Codable {
        var version = 1
        var items: [Item] = []
    }

    private let catalogue: Catalogue, file: String?
    private var kept = Kept(), looks: [[Pixel]] = [], waiting: [(blank: Recogniser.Blank, since: Double)] = [], new = 0
    static let most = 60

    /// `file`: where they are kept, nil for tests that keep nothing.
    init(_ catalogue: Catalogue, file: String?) {
        self.catalogue = catalogue
        self.file = file
        if let file, let data = FileManager.default.contents(atPath: file),
            let old = try? JSONDecoder().decode(Kept.self, from: data), old.version == 1
        {
            kept = old
        }
        looks = kept.items.map { item in
            let b = [UInt8](item.look)
            return (0..<b.count / 3).map { Pixel(Float(b[$0 * 3]), Float(b[$0 * 3 + 1]), Float(b[$0 * 3 + 2]), 0) }
        }
    }
    var count: Int { kept.items.count }
    /// For the log.
    var words: String { count == 0 ? "" : "; \(count) items without a name are kept, \(new) of them new" }

    /// Looks at the fields without a name in a picture that was read just now. One is kept when it has looked the same
    /// for a second. `now` in seconds.
    func see(_ blanks: [Recogniser.Blank], _ screen: Screen, _ v: Picture, now: Double) {
        guard let file, count < Unnamed.most, !blanks.isEmpty else {
            waiting = []
            return
        }
        waiting = blanks.map { b in
            (
                b,
                waiting.first {
                    abs($0.blank.field.x - b.field.x) < 0.5 && abs($0.blank.field.y - b.field.y) < 0.5
                        && Recogniser.differ($0.blank.look, b.look) < 1
                }?.since ?? now
            )
        }
        var isNew = false
        for (b, since) in waiting
        where now - since >= 1 && count < Unnamed.most && isWhole(b, screen, v)
            && !looks.contains(where: { Recogniser.differ($0, b.look) < 2 })
        {
            guard let picture = Unnamed.picture(v, b.field, screen == .bag ? 70 : 88) else { continue }
            let look = Data(b.look.flatMap { p in (0..<3).map { UInt8(max(0, min(255, p[$0].rounded()))) } })
            kept.items.append(
                Item(
                    list: String(screen.rawValue), guess: b.guess.map { catalogue.names[$0.item] } ?? "",
                    lead: b.guess?.lead ?? 0, miss: b.guess?.miss ?? 0, fits: b.guess?.fits ?? false, look: look,
                    picture: picture))
            looks.append(b.look)
            new += 1
            isNew = true
        }
        guard isNew, let data = try? JSONEncoder().encode(kept) else { return }
        try? data.write(to: URL(fileURLWithPath: file), options: .atomic)
        chmod(file, 0o600)
    }

    /// Whether there is an item, and nothing of it is hidden at the end of the strip.
    private func isWhole(_ b: Recogniser.Blank, _ screen: Screen, _ v: Picture) -> Bool {
        if screen == .compact, !(58..<Float(v.width) - 75 ~= b.field.x) { return false }
        let back = Pixel(b.field.back, 0)
        return b.look.filter { $0 != .zero && abs($0 - back).max() > 20 }.count >= 8
    }

    /// The square around the middle of a field, as a PNG.
    private static func picture(_ v: Picture, _ f: Field, _ side: Int) -> Data? {
        let x = max(0, min(v.width - side, Int(f.x) - side / 2))
        let y = max(0, min(v.height - side, Int(f.y) - side / 2))
        let out = NSMutableData()
        guard
            let c = CGContext(
                data: v.at(x, y), width: side, height: side, bitsPerComponent: 8, bytesPerRow: v.row,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            let image = c.makeImage(), let d = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(d, image, nil)
        return CGImageDestinationFinalize(d) ? out as Data : nil
    }
}
