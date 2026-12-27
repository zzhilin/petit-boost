import Accelerate
import Foundation
import simd

/// Finds the building list or the bag in the game's picture, and says which item is in which field. Used from one
/// thread.
///
/// What was named stays named as long as nothing changes in its field, or the whole list moves and takes it along.
/// Everything else is looked up again, so nothing of an old page stays on a new one.
final class Recogniser {
    private(set) var screen = Screen.none  // what the last picture showed
    private let catalogue: Catalogue, matcher: Matcher
    private var slots: [Slot] = [], shown = Reading()
    init(_ catalogue: Catalogue) {
        self.catalogue = catalogue
        matcher = Matcher(catalogue)
    }

    /// A field of the last picture.
    private struct Slot {
        var field: Field, pixels: [UInt8]  // as it was in the last picture
        // how it looked when it was looked up, very small, and what was found in it
        var look: [Pixel], item: Int?, card: Bool
        var moved = false  // it came here with the list, so it has to be checked
        var guess: Matcher.Answer?  // what it looks most like, sure or not
    }

    /// The parts of the next picture it needs, all with scale 1. Only a small one as long as no list is open. The
    /// buttons of all lists are always in them.
    func wants(width w: Int) -> [Area] {
        switch screen {
        case .expanded:
            return [
                Area(x: 0, y: 309, w: w, h: 391), Area(x: min(774, w - 192), y: 210, w: w - min(774, w - 192), h: 99),
            ]
        case .compact: return [Area(x: 0, y: 604, w: w, h: 96), Area(x: w - 192, y: 210, w: 158, h: 394)]
        case .bag: return [Area(x: w - 430, y: 46, w: 430, h: 654)]
        default: return [Lists.buttons(width: w)]
        }
    }

    /// Reads one picture. The view is up to date in the areas it asked for last. Names of items that move with the list
    /// are kept, not looked up again.
    func read(_ v: Picture) -> Reading {
        let now = v.width >= 960 ? Lists.open(v, screen) : .none
        // the parts with the new list come with the next picture
        if now != screen || v.width != shown.width || now == .none {
            reset()
            screen = now
            shown = Reading(screen: now, width: v.width)
            return shown
        }
        let fields = now == .bag ? Lists.discs(v) : Lists.tiles(v, now)
        let edge = now == .bag ? 44 : 58
        shown.top = now == .expanded && Lists.plants(v) ? 360 : Reading().top
        /// The slot that was at a field's place, when the list has moved by `d` since.
        func slot(_ f: Field, _ d: SIMD2<Float> = .zero, _ reach: Float) -> Int? {
            slots.firstIndex {
                abs($0.field.x + d.x - f.x) < (now == .bag ? max(reach, 4) : reach)
                    && abs($0.field.y + d.y - f.y) < reach && (now == .compact || $0.field.column == f.column)
            }
        }
        // which slot each field was in the last picture
        var before = fields.map { slot($0, .zero, 0.5) }
        // nothing has changed in it
        let still = zip(fields, before).map { f, k in k.map { same(v, f, slots[$0].pixels, edge) } ?? false }
        var next = zip(still, before).map { $0 ? slots[$1!] : nil }
        // now there is time for some that came with the list
        let checks = fields.indices.filter { next[$0]?.moved == true }.prefix(8)
        if checks.isEmpty, fields.count == slots.count, still.allSatisfy({ $0 }) { return shown }

        let looks = fields.indices.map { still[$0] && !checks.contains($0) ? [] : look(v, fields[$0], Float(edge)) }
        /// Field i has what was in slot k, if it looks like that.
        func take(_ i: Int, _ k: Int?, _ limit: Float) {
            guard next[i] == nil, let k, slots[k].item != nil, Recogniser.differ(slots[k].look, looks[i]) < limit else {
                return
            }
            next[i] = slots[k]
            next[i]!.field = fields[i]
            next[i]!.pixels = cut(v, fields[i], edge)
            next[i]!.moved = true
        }
        for i in fields.indices { take(i, before[i], 1) }  // at the end of its way the list only creeps
        if 2 * next.filter({ $0 == nil }).count > fields.count, let d = shift(fields, looks, now) {
            for i in fields.indices where next[i] == nil {
                before[i] = slot(fields[i], d, 5)
                take(i, before[i], Recogniser.alike)
            }
        }

        // had a name, look different now
        let unsure = fields.indices.filter { next[$0] == nil } + checks
        let others = unsure.filter { next[$0] == nil && before[$0].map { slots[$0].item != nil } == true }.count
        for (i, a) in zip(unsure, matcher.look(v, unsure.map { fields[$0] }, now)) {
            var new = Slot(
                field: fields[i], pixels: next[i]?.pixels ?? cut(v, fields[i], edge), look: looks[i],
                item: a?.sure == true ? a!.item : nil, card: a?.card == true)
            // Its light has changed, or something lies over it, for example the pointer. Then it keeps its name if
            // nothing else looks more like it, or if nothing fits but enough of it is as it was. The latter only for
            // one or two fields: where many have changed there are other items, and cards, for example, look alike in
            // parts. And never when it shows what was in another field: when an item is used up, those after it move
            // up.
            if new.item == nil, let old = before[i].map({ slots[$0] }), let item = old.item,
                a?.item == item && a?.card == old.card || others <= 2 && a?.fits != true && covered(old, looks[i])
            {
                let own = Recogniser.differ(old.look, looks[i])
                if !slots.contains(where: { 2 * Recogniser.differ($0.look, looks[i]) < own }) {
                    new.item = item
                    new.card = old.card
                    new.look = old.look
                }
            }
            new.guess = a
            next[i] = new
        }
        slots = next.map { $0! }
        shown.tags = slots.compactMap { s in
            s.item.flatMap {
                catalogue.unnamed.contains($0)
                    ? nil : Tag(x: s.field.x, y: s.field.y, name: (s.card ? Catalogue.card : "") + catalogue.names[$0])
            }
        }
        return shown
    }

    /// A field without a name: how it looks, very small, and what it looks most like.
    struct Blank { let field: Field, look: [Pixel], guess: Matcher.Answer? }
    var blanks: [Blank] {
        slots.filter { $0.item == nil }.map { Blank(field: $0.field, look: $0.look, guess: $0.guess) }
    }

    /// Forgets the list it saw last.
    func reset() {
        screen = .none
        slots = []
        shown = Reading()
    }

    // MARK: - Following the list

    /// How far the list has moved since the last picture. nil when it is another list or page, or when that is not
    /// clear: then everything is looked up again, which costs little.
    private func shift(_ fields: [Field], _ looks: [[Pixel]], _ screen: Screen) -> SIMD2<Float>? {
        let sideways = screen == .compact
        func along(_ f: Field) -> Float { sideways ? f.x : f.y }
        var tries: [(d: Float, pairs: Int, alike: Int, credit: Float)] = []
        for f in fields {
            for s in slots where sideways || s.field.column == f.column {
                let d = along(f) - along(s.field)
                if !tries.contains(where: { abs($0.d - d) < 6 }) { tries.append((d, 0, 0, 0)) }
            }
        }
        for t in tries.indices {
            for (f, look) in zip(fields, looks) where !look.isEmpty {
                guard
                    let s = slots.first(where: {
                        (sideways || $0.field.column == f.column) && abs(along($0.field) + tries[t].d - along(f)) < 5
                    })
                else { continue }
                let d = Recogniser.differ(s.look, look)
                tries[t].pairs += 1
                if d <= Recogniser.alike {
                    tries[t].alike += 1
                    tries[t].credit += Recogniser.alike - d
                }
            }
        }
        tries.sort { $0.credit > $1.credit }
        guard let best = tries.first, best.alike >= 4, 2 * best.alike >= best.pairs,
            tries.count < 2 || best.credit > 1.5 * tries[1].credit, abs(best.d) > 0.25
        else { return nil }
        return sideways ? SIMD2(best.d, 0) : SIMD2(0, best.d)
    }

    /// How much two looks may differ on average (PetitLabels' limit) and how much they do.
    private static let alike: Float = 5
    static func differ(_ a: [Pixel], _ b: [Pixel]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        var s = Pixel.zero
        for i in a.indices { s += abs(a[i] - b[i]) }
        return s.sum() / Float(3 * a.count)
    }

    private let averages = Averages(), part = Room<Pixel>(64 * 64, .zero), small = Room<Pixel>(12 * 12, .zero)
    /// A field as 12 x 12 colours, without the corners that have signs and the amount.
    private func look(_ v: Picture, _ f: Field, _ edge: Float) -> [Pixel] {
        let left = max(0, min(v.width - 64, Int(f.x) - 32))
        let top = max(0, min(v.height - 64, Int(f.y) - 32))
        for y in 0..<64 {
            part.at.advanced(by: y * 64).withMemoryRebound(to: Float.self, capacity: 256) {
                vDSP_vfltu8(v.at(left, top + y), 1, $0, 1, 256)
            }
        }
        averages.take(part.at, 64, 64, x: f.x - Float(left), y: f.y - Float(top), size: edge, 12, small.at)
        return (0..<144).map { p in
            let x = p % 12
            let y = p / 12
            if x < 3 && y < 3 || x > 6 && y > 8 || x < 3 && y > 8 { return .zero }
            var c = small.at[p]
            c.w = 0
            return c
        }
    }

    /// Whether something only lies over an item: a quarter of what can be seen of it is as it was when it got its name.
    /// The pointer leaves about that much of it even when it lies right on its middle, and no other item looks that
    /// much like it (measured with 19,848 pairs).
    private func covered(_ old: Slot, _ now: [Pixel]) -> Bool {
        let back = Pixel(old.field.back, 0)
        var all = 0
        var same = 0
        for (was, now) in zip(old.look, now) where was != .zero && abs(was - back).max() > 20 {
            all += 1
            if abs(was - now).max() < 8 { same += 1 }
        }
        return 4 * same > all
    }

    /// The pixels of a field, and whether they are still the same. A little noise doesn't count, and not the byte that
    /// nobody uses.
    private func cut(_ v: Picture, _ f: Field, _ edge: Int) -> [UInt8] {
        let (x, y) = corner(v, f, edge)
        let row = edge * 4
        return Array(unsafeUninitializedCapacity: edge * row) { out, n in
            for j in 0..<edge { memcpy(out.baseAddress! + j * row, v.at(x, y + j), row) }
            n = edge * row
        }
    }
    private func same(_ v: Picture, _ f: Field, _ pixels: [UInt8], _ edge: Int) -> Bool {
        let (x, y) = corner(v, f, edge)
        guard pixels.count == edge * edge * 4 else { return false }
        return pixels.withUnsafeBytes { was in
            var most = SIMD16<UInt8>.zero
            for j in 0..<edge {
                let a = UnsafeRawPointer(v.at(x, y + j))
                let b = was.baseAddress! + j * edge * 4
                for i in stride(from: 0, to: edge * 4 - 15, by: 16) {
                    let p = a.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
                    let q = b.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
                    most = pointwiseMax(most, pointwiseMax(p, q) &- pointwiseMin(p, q))
                }
            }
            return (0..<16).allSatisfy { $0 % 4 == 3 || most[$0] <= 6 }
        }
    }
    private func corner(_ v: Picture, _ f: Field, _ edge: Int) -> (Int, Int) {
        (
            max(0, min(v.width - edge, Int(f.x.rounded()) - edge / 2)),
            max(0, min(v.height - edge, Int(f.y.rounded()) - edge / 2))
        )
    }
}
