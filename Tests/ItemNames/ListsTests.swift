import Compression
import Foundation
import ImageIO

/// Paints the lists the way the game does, with the pictures of the catalogue: only as well as the tests of the
/// recogniser need it.
final class MadeUpList {
    let view: Picture, catalogue: Catalogue
    private var packed = [UInt8](repeating: 0, count: Catalogue.pictureBytes),
        scratch = [UInt8](repeating: 0, count: compression_decode_scratch_buffer_size(COMPRESSION_LZFSE))
    private var lines = 0..<700  // the list ends here, whatever is painted
    init(_ catalogue: Catalogue, width: Int = 1280) {
        self.catalogue = catalogue
        view = Picture(width: width)
    }

    /// What lies in a field: an item, one with a white veil, one printed on a card, a card without anything on it, the
    /// left half of one item and the right half of another, or nothing.
    enum Thing {
        case item(Int)
        case veiled(Int)
        case card(Int)
        case empty
        case halves(Int, Int)
        case nothing
        /// Its item, or the first one. The signs and the amount depend on it, so they go along when a thing gets
        /// another place.
        var number: Int {
            switch self {
            case .item(let n), .veiled(let n), .card(let n), .halves(let n, _): return n
            case .empty, .nothing: return 0
            }
        }
    }
    /// Where something is, and whether all of it can be seen.
    typealias Place = (thing: Thing, x: Float, y: Float, whole: Bool)
    private static let tile = SIMD3<Float>(75, 83, 90), paper = SIMD3<Float>(203, 225, 229),
        cream = SIMD3<Float>(226, 249, 254), dark = SIMD3<Float>(46, 53, 60)

    /// The game's world: patches in many colours.
    func world() {
        lines = 0..<700
        for y in 0..<700 {
            for x in 0..<view.width {
                let p = view.at(x, y)
                p[0] = UInt8(60 + (x / 40 * 37 + y / 50 * 61) % 120)
                p[1] = UInt8(70 + (x / 33 * 53 + y / 47 * 29) % 110)
                p[2] = UInt8(80 + (x / 51 * 41 + y / 39 * 71) % 100)
                p[3] = 255
            }
        }
    }

    /// One of the lists with these things, scrolled by so many units. Gives back where they are. `plants`: the expanded
    /// list with the orange mark and the row of sub-categories, 48 units high.
    func paint(_ screen: Screen, _ things: [Thing], scroll: Float = 0, button: Bool = true, plants: Bool = false)
        -> [Place]
    {
        world()
        let w = Float(view.width)
        if screen == .bag {
            fill(w - 220, 350, 350, MadeUpList.paper) { x, _ in x > -200 && x < 185 }
            if button {
                fill(w - 60, 677, 12, MadeUpList.dark) { x, y in
                    let r = x * x + y * y
                    return r > 6.8 * 6.8 && r < 9.8 * 9.8
                }
            }
            lines = 64..<640
        } else {
            if button {
                for from in [Float(52), 113, 174] {
                    let y: Float = screen == .expanded ? 270 : 560
                    fill(w - from + 0.5, y + 0.5, 18, MadeUpList.dark) { $0 * $0 + $1 * $1 < 18 * 18 }
                    fill(w - from + 0.5, y + 0.5, 6, MadeUpList.cream) { $0 * $0 + $1 * $1 < 30 }
                }
            }
            if plants { fill(798, 288, 30, SIMD3(96, 213, 251)) { abs($0) < 24 && abs($1) < 4 } }
            lines = screen == .expanded ? (plants ? 382 : 334)..<700 : 0..<700
        }
        let across = Int((w - 62) / 87)
        return things.enumerated().compactMap { i, thing in
            var x = 69.5 + 87 * Float(i) - scroll
            var y: Float = 650
            var whole = x >= 69 && x <= w - 76
            if screen == .expanded {
                x = 69.5 + 87 * Float(i % across)
                let first: Float = plants ? 425 : 377
                y = first + 87 * Float(i / across) - scroll
                whole = y >= first - 4 && y <= 664
            }
            if screen == .bag {
                let c = i % 4
                let r = Float(i / 4) - scroll / 68.8
                y = 99 + 68.8 * r + Float(c) * (2.05 - 0.216 * r)
                let q = y - 360
                x = w - [360.5, 291.5, 221.5, 151.5][c] + 0.000203 * q * q - 0.0123 * q
                whole = y >= 96 && y <= 607
            }
            guard x > -45, x < w + 45, y > 20, y < 745 else { return nil }
            if screen == .bag { disc(x, y, thing, thing.number) } else { tile(x, y, thing, thing.number) }
            return (thing, x, y, whole)
        }
    }

    private func tile(_ x: Float, _ y: Float, _ thing: Thing, _ i: Int) {
        fill(x, y, 41, MadeUpList.tile) {
            let a = $0 / 39.4
            let b = $1 / 40.3
            return a * a * a * a + b * b * b * b < 1
        }
        put(thing, x - 0.2, y + 0.1, size: 69.1, line: 0)
        // the amount
        let digits = 1 + i % 3
        fill(x, y, 41, MadeUpList.tile) { $0 > 12.9 - 10.7 * Float(digits - 1) && $0 < 30 && $1 > 14 && $1 < 34 }
        for k in 0..<digits {
            fill(x + 23.7 - 10.7 * Float(k), y + 24, 8, MadeUpList.cream) { abs($0) < 3 && abs($1) < 6 }
        }
    }
    private func disc(_ x: Float, _ y: Float, _ thing: Thing, _ i: Int) {
        var quality = i % 4
        switch thing {
        case .item(let n), .veiled(let n): if catalogue.quality[n] >= 0 { quality = catalogue.quality[n] }
        default: break
        }
        fill(x, y, 30, Lists.precious[quality]) { $0 * $0 + $1 * $1 < 29.2 * 29.2 }
        var printed: Int?
        if case .card(let n) = thing { printed = n }
        if case .empty = thing { printed = -1 }
        if let printed {
            for (w, h, c) in [(Float(39.7), Float(41.6), MadeUpList.dark), (38.1, 40, MadeUpList.cream)] {
                fill(x, y, 30, c) {
                    let q = MadeUpList.upright($0, $1)
                    return abs(q.x) < w / 2 && abs(q.y) < h / 2
                }
            }
            fill(x, y, 24, SIMD3(198, 206, 220), lighter: SIMD3(16, 33, 24)) {
                let q = MadeUpList.upright($0, $1)
                return abs(q.x) < 15.5 && abs(q.y) < 17
            }
            if printed >= 0 { item(printed, x, y, size: 34.8, line: 0.4, turned: true) }
        } else {
            put(thing, x - 0.2, y + 0.1, size: 53.25, line: 1)
        }
        // a sign
        if i % 3 == 0 {
            fill(x - 17.4, y - 17.7, 11, SIMD3(60, 180, 140)) { $0 * $0 + $1 * $1 < 100 }
            fill(x - 17.4, y - 17.7, 9, MadeUpList.cream) { abs($0 + $1) < 3 && abs($0 - $1) < 9 }
        }
        for k in 0..<i % 3 {
            fill(x + (i % 3 == 1 ? 19.1 : 13.9) + 7.8 * Float(k), y + 16.5, 9, MadeUpList.cream) {
                abs($0) < 4 && abs($1) < 7
            }
            fill(x + (i % 3 == 1 ? 19.1 : 13.9) + 7.8 * Float(k), y + 16.5, 8, MadeUpList.dark) {
                abs($0) < 2.5 && abs($1) < 5.5
            }
        }
    }
    private static func upright(_ x: Float, _ y: Float) -> SIMD2<Float> {
        let a = Float(-15.7) * .pi / 180
        return SIMD2(x * cos(a) - y * sin(a), x * sin(a) + y * cos(a))
    }

    /// The pixels around a place, as far as the list goes.
    private func around(_ x: Float, _ y: Float, _ reach: Float) -> (Range<Int>, Range<Int>) {
        func span(_ at: Float, _ all: Range<Int>) -> Range<Int> {
            (Int(at - reach)..<Int(at + reach) + 2).clamped(to: all)
        }
        return (span(x, 0..<view.width), span(y, lines))
    }
    /// Everything that `inside` says yes to gets this colour, with soft edges. It is asked for places seen from x, y. A
    /// card's middle is lighter further down.
    private func fill(
        _ x: Float, _ y: Float, _ reach: Float, _ c: SIMD3<Float>, lighter: SIMD3<Float> = .zero,
        _ inside: (Float, Float) -> Bool
    ) {
        let (across, down) = around(x, y, reach)
        for j in down {
            for i in across {
                var n: Float = 0
                for k in 0..<16
                where inside(Float(i) + (Float(k % 4) + 0.5) / 4 - x, Float(j) + (Float(k / 4) + 0.5) / 4 - y) {
                    n += 1
                }
                if n > 0 {
                    mix(
                        i, j,
                        SIMD4(
                            c + lighter
                                * max(
                                    0, min(1, (MadeUpList.upright(Float(i) + 0.5 - x, Float(j) + 0.5 - y).y + 9) / 22)),
                            1) * (n / 16))
                }
            }
        }
    }
    // c: already times its cover
    private func mix(_ i: Int, _ j: Int, _ c: SIMD4<Float>) {
        let p = view.at(i, j)
        for k in 0..<3 { p[k] = UInt8(max(0, min(255, Float(p[k]) * (1 - c.w) + c[k] + 0.5))) }
    }

    private func put(_ thing: Thing, _ x: Float, _ y: Float, size: Float, line: Float) {
        switch thing {
        case .item(let n), .card(let n): item(n, x, y, size: size, line: line)
        case .veiled(let n): item(n, x, y, size: size, line: line, veil: 0.3)
        case .halves(let a, let b):
            item(a, x, y, size: size, line: line, half: -1)
            item(b, x, y, size: size, line: line, half: 1)
        case .nothing, .empty: break
        }
    }
    /// An item with the middle of what is painted in it at x, y. `size`: of its whole picture. `line`: how strong the
    /// dark line around it is. `veil`: how white it is further down.
    private func item(
        _ n: Int, _ x: Float, _ y: Float, size: Float, line: Float, turned: Bool = false, half: Float = 0,
        veil: Float = 0
    ) {
        packed.withUnsafeMutableBufferPointer { p in
            scratch.withUnsafeMutableBytes { catalogue.unpack(n, into: p.baseAddress!, $0.baseAddress!) }
        }
        let s = Catalogue.side
        var l = s
        var r = -1
        var t = s
        var b = -1
        for y in 0..<s {
            for x in 0..<s where packed[(y * s + x) * 4 + 3] > 14 {
                l = min(l, x)
                r = max(r, x)
                t = min(t, y)
                b = y
            }
        }
        // a small picture needs more than one look for each pixel
        let u = Float(s) / size
        let (across, down) = around(x, y, size * 0.75)
        let fine = turned ? 3 : 1
        /// Between four fields of the picture.
        func at(_ x: Float, _ y: Float) -> SIMD4<Float> {
            let a = x - 0.5
            let b = y - 0.5
            let i = Int(a.rounded(.down))
            let j = Int(b.rounded(.down))
            let f = a - Float(i)
            let g = b - Float(j)
            func one(_ i: Int, _ j: Int) -> SIMD4<Float> {
                guard i >= 0, j >= 0, i < s, j < s else { return .zero }
                let p = (j * s + i) * 4
                return SIMD4(Float(packed[p]), Float(packed[p + 1]), Float(packed[p + 2]), Float(packed[p + 3]))
                    * SIMD4(255, 255, 255, 1) / 63
            }
            return (one(i, j) * (1 - f) + one(i + 1, j) * f) * (1 - g)
                + (one(i, j + 1) * (1 - f) + one(i + 1, j + 1) * f) * g
        }
        for j in down {
            for i in across {
                var c = SIMD4<Float>.zero
                for k in 0..<fine * fine {
                    var d = SIMD2(
                        Float(i) + (Float(k % fine) + 0.5) / Float(fine) - x,
                        Float(j) + (Float(k / fine) + 0.5) / Float(fine) - y)
                    if d.x * half < 0 { continue }
                    if turned { d = MadeUpList.upright(d.x, d.y) }
                    let px = Float(l + r + 1) / 2 + d.x * u
                    let py = Float(t + b + 1) / 2 + d.y * u
                    var q = at(px, py)
                    if line > 0 {
                        var o: Float = 0
                        for a in 0..<8 {
                            o = max(o, at(px + u * cos(Float(a) * .pi / 4), py + u * sin(Float(a) * .pi / 4)).w)
                        }
                        q += SIMD4(47, 75, 87, 1) * (o * (1 - q.w) * line)
                    }
                    let white = SIMD4(repeating: q.w) * SIMD4(255, 255, 255, 1)
                    q += (white - q) * (veil * max(0, min(1, (d.y + 12) / 15)))
                    c += q / Float(fine * fine)
                }
                if c.w > 0 { mix(i, j, c) }
            }
        }
    }
    /// The pointer, as large as in the pictures we have: about two thirds of an item in the bag.
    func pointer(_ x: Float, _ y: Float) {
        fill(x, y, 24, MadeUpList.dark) { abs($0) + abs($1) < 19 }
        fill(x, y, 20, SIMD3(240, 250, 250)) { abs($0) + abs($1) < 16 }
    }
    /// Everything as dark as behind a question the game asks.
    func dim() {
        for y in 0..<700 {
            for x in 0..<view.width {
                let p = view.at(x, y)
                for k in 0..<3 { p[k] = UInt8(Float(p[k]) * 0.55) }
            }
        }
    }
}

extension NameTests {
    private typealias Thing = MadeUpList.Thing

    /// Reads a picture the way the helper does it: only the areas that were asked for are up to date, the rest is
    /// rubbish.
    private static func read(_ r: Recogniser, _ m: MadeUpList) -> Reading {
        let v = Picture(width: m.view.width)
        memset(v.pixels, 0x5a, v.row * v.height)
        for a in r.wants(width: v.width) {
            for y in a.y..<a.y + a.h { memcpy(v.at(a.x, y), m.view.at(a.x, y), a.w * 4) }
        }
        return r.read(v)
    }
    /// So many items that can be in this list, spread over the whole catalogue.
    private static func some(_ c: Catalogue, _ screen: Screen, _ n: Int, _ from: Int = 0) -> [Thing] {
        let all = c.names.indices.filter { screen == .bag || c.kinds[$0] != .clothes }
        return (0..<n).map { .item(all[(from + $0 * all.count / n) % all.count]) }
    }
    /// What is written where: how many are right, which are missing (of the things that can be seen completely and have
    /// a name) or wrong, and how far one is from its item at most.
    private typealias Result = (right: Int, missing: [String], wrong: [String], off: Float)
    private static func judge(_ c: Catalogue, _ tags: [Tag], _ places: [MadeUpList.Place]) -> Result {
        var left = tags
        var right = 0
        var missing: [String] = []
        var wrong: [String] = []
        var off: Float = 0
        for p in places {
            var name: String?
            switch p.thing {
            case .item(let n), .veiled(let n): name = c.names[n]
            case .card(let n): name = "创想卡·" + c.names[n]
            default: break
            }
            if c.unnamed.contains(p.thing.number) { name = nil }
            guard let i = left.firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) < 20 }) else {
                if let name, p.whole { missing.append(name) }
                continue
            }
            let t = left.remove(at: i)
            off = max(off, hypot(t.x - p.x, t.y - p.y))
            if t.name == name { right += 1 } else { wrong.append("\(name ?? "nothing we know") is called \(t.name)") }
        }
        return (right, missing, wrong + left.map { "\($0.name) where there is nothing" }, off)
    }

    /// The items of all three lists, also on a display that isn't 16:9.
    static func listNames(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        for (screen, n, width) in [
            (Screen.compact, 13, 1280), (.expanded, 56, 1280), (.expanded, 48, 1114), (.bag, 32, 1280),
            (.bag, 32, 1114),
        ] {
            let r = Recogniser(c)
            let m = MadeUpList(c, width: width)
            var right = 0
            var missing: [String] = []
            var wrong: [String] = []
            var off: Float = 0
            for page in 0..<3 {
                let places = m.paint(screen, some(c, screen, n, page * 7))
                _ = read(r, m)
                let now = read(r, m)
                let j = judge(c, now.tags, places)
                right += j.right
                missing += j.missing
                wrong += j.wrong
                off = max(off, j.off)
                check(
                    now.screen == screen && now.width == width && now.top == 312,
                    "\(screen), \(width) units wide: is seen")
            }
            check(
                wrong.isEmpty && missing.count * 50 <= right && off < 1.5,
                "\(screen), \(width) units wide: \(right) names right, missing: \(missing), wrong: \(wrong), at most \(off) units from its item"
            )
        }
        let r = Recogniser(c)
        let m = MadeUpList(c)
        let p = m.paint(.expanded, some(c, .expanded, 42, 9), plants: true)
        _ = read(r, m)
        let plants = read(r, m)
        let j = judge(c, plants.tags, p)
        check(
            plants.top == 360 && j.wrong.isEmpty && j.missing.count <= 1,
            "the page of plants begins at \(plants.top): \(j)")
    }

    /// Things that differ only in a small sign, items with the same picture, cards, fish with a veil, and things that
    /// nobody knows.
    static func listTwins(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        func page(_ screen: Screen, _ things: [Thing]) -> Result {
            let r = Recogniser(c)
            let m = MadeUpList(c)
            let p = m.paint(screen, things)
            _ = read(r, m)
            return judge(c, read(r, m).tags, p)
        }
        let seeds = c.names.indices.filter { c.names[$0].hasSuffix("种子") }.prefix(56)
        let a = page(.expanded, seeds.map { .item($0) })
        let b = page(.bag, seeds.suffix(32).map { .item($0) })
        check(
            a.wrong.isEmpty && b.wrong.isEmpty && a.missing.count + b.missing.count < 5,
            "seeds: \(a.right + b.right) right, missing: \(a.missing + b.missing), wrong: \(a.wrong + b.wrong)")
        let same = page(.expanded, c.unnamed.sorted().filter { c.kinds[$0] != .clothes }.prefix(56).map { .item($0) })
        check(same.wrong.isEmpty, "items that share their picture stay without a name: \(same.wrong)")
        let furniture = c.names.indices.filter { c.kinds[$0] == .furniture }
        let cards = page(.bag, (0..<32).map { $0 % 4 == 3 ? .item(furniture[$0 * 30]) : .card(furniture[$0 * 30 + 5]) })
        check(
            cards.wrong.isEmpty && cards.missing.count <= 2,
            "cards: \(cards.right) right, missing: \(cards.missing), wrong: \(cards.wrong)")
        let fish = c.names.indices.filter { c.quality[$0] >= 0 && c.kinds[$0] == .other }
        let veiled = page(.bag, (0..<32).map { .veiled(fish[$0 * fish.count / 32]) })
        check(
            veiled.wrong.isEmpty && veiled.missing.count <= 3,
            "things with a veil: \(veiled.right) right, missing: \(veiled.missing), wrong: \(veiled.wrong)")
        for screen in [Screen.expanded, .bag] {
            let none = page(
                screen,
                (0..<32).map { $0 % 4 == 3 ? .nothing : .halves(furniture[$0 * 31 + 3], fish[$0 * fish.count / 32]) })
            check(none.wrong.isEmpty, "\(screen): what nobody knows gets no name: \(none.wrong)")
        }
    }

    /// The names go along while the list moves, by parts of a unit, by whole rows, back and forth, and none gets lost
    /// on the way.
    static func listScrolling(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        for (screen, n) in [(Screen.compact, 60), (.expanded, 140), (.bag, 80)] {
            let r = Recogniser(c)
            let m = MadeUpList(c)
            let things = some(c, screen, n, 5)
            _ = m.paint(screen, things)
            _ = read(r, m)
            _ = read(r, m)
            var wrong: [String] = []
            var lost: [String] = []
            var before: [String: Bool] = [:]
            for to in [Float(0), 0.4, 3.3, 11, 30.5, 74, 161, 161, 158, 120, 33, 0, 0] {
                let p = m.paint(screen, things, scroll: to)
                let t = read(r, m).tags
                wrong += judge(c, t, p).wrong
                var now: [String: Bool] = [:]
                for q in p {
                    if case .item(let k) = q.thing {
                        let has = t.contains { $0.name == c.names[k] }
                        now[c.names[k]] = has && q.whole
                        if q.whole && !has && before[c.names[k]] == true { lost.append("\(c.names[k]) at \(to)") }
                    }
                }
                before = now
            }
            check(wrong.isEmpty && lost.isEmpty, "\(screen) while it scrolls: wrong \(wrong), lost \(lost)")
            for _ in 0..<8 { _ = read(r, m) }
            let j = judge(c, read(r, m).tags, m.paint(screen, things))
            check(j.wrong.isEmpty && j.missing.count <= 1, "\(screen) after scrolling: \(j)")
        }
    }

    /// Other items in the same places, another list, or none: nothing of the old names stays, not even for one picture.
    static func listChanges(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        let r = Recogniser(c)
        let m = MadeUpList(c)
        for (k, screen) in [Screen.expanded, .expanded, .bag, .bag, .compact, .compact].enumerated() {
            let p = m.paint(screen, some(c, screen, 56, 11 + 5 * k))
            let first = read(r, m)
            let j = judge(c, first.tags, p)
            check(j.wrong.isEmpty, "\(screen), the first picture of page \(k): \(j.wrong)")
            _ = read(r, m)
            let then = judge(c, read(r, m).tags, p)
            check(then.wrong.isEmpty && then.missing.count <= 1, "\(screen), page \(k) soon after: \(then)")
        }
        // One thing is used up and those after it move up. Every second one is nothing we know and looks half like the
        // one before it, but it doesn't get its name for that.
        let furniture = c.names.indices.filter { c.kinds[$0] == .furniture }
        for (screen, n) in [(Screen.compact, 13), (.expanded, 56), (.bag, 32)] {
            for used in [0, n / 2, n - 2] {
                let r = Recogniser(c)
                let m = MadeUpList(c)
                var things = (0..<n).map { i -> Thing in
                    let a = furniture[i / 2 * 29]
                    return i % 2 == 0 ? .item(a) : .halves(a, furniture[i / 2 * 29 + 1])
                }
                func names() -> [String] {
                    let p = m.paint(screen, things)
                    for _ in 0..<3 { _ = read(r, m) }
                    return judge(c, read(r, m).tags, p).wrong
                }
                let before = names()
                things.remove(at: used)
                let after = names()
                check(
                    after.count <= before.count, "\(screen), number \(used) is used up: \(before) before, \(after) then"
                )
            }
        }
        m.world()
        let gone = read(r, m)
        check(gone.screen == .none && gone.tags.isEmpty, "closed: \(gone.screen), \(gone.tags.count) names")
        check(r.wants(width: 1280).count == 1, "only one area while no list is open")
    }

    /// An item keeps its name while the pointer lies on it, also when the list moves below the pointer. But no name of
    /// an old page stays because the new one looks a little like it.
    static func listCovered(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        for (screen, n) in [(Screen.expanded, 140), (.bag, 80), (.compact, 14)] {
            let r = Recogniser(c)
            let m = MadeUpList(c)
            let things = some(c, screen, n, 23)
            let size = m.view.row * m.view.height
            var p = m.paint(screen, things)
            var lost: [String] = []
            let clean = Data(bytes: m.view.pixels, count: size)
            _ = read(r, m)
            let before = read(r, m).tags
            for own in before.prefix(28) {
                for (dx, dy) in [(Float(14), Float(14)), (6, 4), (-7, 9)] {
                    clean.copyBytes(to: m.view.pixels, count: size)
                    m.pointer(own.x + dx, own.y + dy)
                    if !read(r, m).tags.contains(where: { $0.name == own.name }) {
                        lost.append("\(own.name) (\(dx), \(dy))")
                    }
                }
            }
            check(lost.count <= 2, "\(screen), names lost under the pointer: \(lost)")
            if screen == .compact { continue }
            let x = p[5].x
            let y = p[5].y
            lost = []
            var wrong: [String] = []
            for _ in 0..<9 {
                _ = m.paint(screen, things)
                _ = read(r, m)
            }
            for k in 0..<16 {
                p = m.paint(screen, things, scroll: Float(k) * 13)
                m.pointer(x, y)
                let j = judge(c, read(r, m).tags, p)
                wrong += j.wrong
                if j.missing.count > 2 { lost.append("\(j.missing) at \(k * 13)") }
            }
            check(wrong.isEmpty && lost.isEmpty, "\(screen) moves below the pointer: wrong \(wrong), lost \(lost)")
        }
        let furniture = c.names.indices.filter { c.kinds[$0] == .furniture }
        let r = Recogniser(c)
        let m = MadeUpList(c)
        var wrong: [String] = []
        for page in 0..<4 {
            let p = m.paint(
                .bag, (0..<32).map { page % 2 == 1 && $0 % 4 > 0 ? .empty : .card(furniture[$0 * 30 + page]) })
            for _ in 0..<3 { wrong += judge(c, read(r, m).tags, p).wrong }
        }
        check(wrong.isEmpty, "cards with other things on them: \(wrong)")
    }

    /// Pictures that have no list, or none that can be used now.
    static func listNothing(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        let m = MadeUpList(c)
        func none(_ what: String) {
            let r = Recogniser(c)
            for _ in 0..<2 {
                let x = read(r, m)
                check(x.screen == .none && x.tags.isEmpty, "\(what): \(x.screen), \(x.tags.count) names")
            }
        }
        m.world()
        none("no list")
        for screen in [Screen.compact, .expanded, .bag] {
            let things = some(c, screen, 56)
            _ = m.paint(screen, things)
            m.dim()
            none("\(screen) behind a question")
            _ = m.paint(screen, things, button: false)
            none("\(screen) without its buttons")
        }
        let small = MadeUpList(c, width: 900)
        _ = small.paint(.bag, some(c, .bag, 32))
        let r = Recogniser(c)
        _ = read(r, small)
        check(read(r, small).screen == .none, "a window that is higher than wide")
    }

    /// What nobody knows is kept once, when it has stood still for a second, and what has a name never.
    static func listUnnamed(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        let file = folder + "/without.json"
        let r = Recogniser(c)
        let m = MadeUpList(c)
        let all = c.names.indices.filter { c.kinds[$0] == .furniture }
        var u = Unnamed(c, file: file)
        var now = 0.0
        func show(_ screen: Screen, _ things: [Thing], for seconds: Double) {
            _ = m.paint(screen, things)
            for _ in 0..<Int(seconds * 60) {
                let s = read(r, m).screen
                u.see(r.blanks, s, m.view, now: now)
                now += 1.0 / 60
            }
        }
        let odd: [Thing] = (0..<13).map {
            $0 % 4 == 2 ? .halves(all[$0 * 31 + 3], all[$0 * 57 + 200]) : .item(all[$0 * 40])
        }
        show(.compact, odd, for: 0.8)
        check(u.count == 0 && access(file, F_OK) != 0, "nothing in the first second")
        show(.compact, odd, for: 1)
        let n = u.count
        check(n == 3, "then the three that nobody knows: \(n)")
        show(.compact, odd.reversed(), for: 2)
        check(u.count == n, "not again in another place: \(u.count)")
        var s = stat()
        check(
            stat(file, &s) == 0 && s.st_mode & 0o777 == 0o600 && s.st_size < 200_000,
            "the file is only for this user, \(s.st_size) bytes")
        u = Unnamed(c, file: file)
        check(u.count == n, "they are still there the next time")
        show(.compact, odd, for: 2)
        check(u.count == n, "and known again: \(u.count)")
        show(.bag, (0..<32).map { .item(all[$0 * 25]) }, for: 2)
        check(u.count == n, "nothing that has a name: \(u.count)")
        let kept =
            (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: file))) as? [String: Any])?[
                "items"] as? [[String: Any]]
        check(
            kept?.allSatisfy {
                ($0["picture"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap {
                    CGImageSourceCreateWithData($0 as CFData, nil)
                }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }?.width == 88
            } == true, "each has its picture")
        try FileManager.default.removeItem(atPath: file)
    }

    /// Every picture can be unpacked and has something in it. A file that is cut off is refused, and rubbish instead of
    /// the pictures does no harm.
    static func listCatalogue(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        check(
            c.names.count > 3000 && Set(c.names).count == c.names.count && c.kinds.count == c.names.count
                && c.quality.count == c.names.count, "\(c.names.count) items")
        check(
            c.unnamed.allSatisfy(c.names.indices.contains) && c.unnamed.count < 100,
            "\(c.unnamed.count) without a name of their own")
        var p = [UInt8](repeating: 0, count: Catalogue.pictureBytes)
        var scratch = [UInt8](repeating: 0, count: compression_decode_scratch_buffer_size(COMPRESSION_LZFSE))
        var empty: [String] = []
        func unpack(_ c: Catalogue, _ item: Int) {
            p.withUnsafeMutableBufferPointer { q in
                scratch.withUnsafeMutableBytes { c.unpack(item, into: q.baseAddress!, $0.baseAddress!) }
            }
        }
        for i in c.names.indices {
            unpack(c, i)
            if !p.contains(where: { $0 > 15 }) || p.contains(where: { $0 > 63 }) { empty.append(c.names[i]) }
        }
        check(empty.isEmpty, "pictures without anything in them: \(empty)")

        // A small file with two items, the second one damaged.
        let one = [UInt8](repeating: 40, count: p.count)
        var packed = [UInt8](repeating: 0, count: 4096)
        let n = compression_encode_buffer(&packed, packed.count, one, one.count, nil, COMPRESSION_LZFSE)
        let list: [String: Any] = [
            "version": 2, "names": ["a", "b"], "kinds": [0, 1], "quality": [-1, 2], "pinyin": ["a", "b"],
            "ends": [n, 2 * n], "unnamed": [Int](), "flowers": [String](), "digits": [3],
            "blocks": ["pictures": ["at": 0, "shape": [2 * n]], "digits": ["at": 2 * n, "shape": [1, 12, 8]]],
        ]
        let head = try JSONSerialization.data(withJSONObject: list)
        let length = withUnsafeBytes(of: UInt32(head.count).littleEndian) { Data($0) }
        let file = URL(fileURLWithPath: folder + "/names.bin")
        let whole =
            Data("PBNAMES1".utf8) + length + head + Data(packed[0..<n]) + Data((0..<n).map { UInt8($0 * 37 % 251) })
            + Data(count: 96)
        func open(_ d: Data) -> Catalogue? {
            try? d.write(to: file)
            return Catalogue(file: file.path)
        }
        guard let small = open(whole) else { return check(false, "a small file is read") }
        unpack(small, 0)
        check(p == one, "its picture is as it was")
        unpack(small, 1)
        check(p.count == one.count, "a damaged picture does no harm")
        check(
            stride(from: 0, to: whole.count, by: 3).allSatisfy { open(whole.prefix($0)) == nil }
                && open(Data("PBNAMES2".utf8) + whole.dropFirst(8)) == nil,
            "a file that is cut off, or of another kind, is refused")
        try FileManager.default.removeItem(at: file)
    }
}
