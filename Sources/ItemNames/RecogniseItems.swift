import Accelerate
import Compression
import Foundation
import simd

/// Blue, green, red and one more number: nothing in the game's picture, the cover in an item's.
typealias Pixel = SIMD4<Float>

/// Room for numbers that is used again and again, so nothing is made anew for each picture.
final class Room<T> {
    let at: UnsafeMutablePointer<T>
    init(_ count: Int, _ value: T) {
        at = .allocate(capacity: count)
        at.initialize(repeating: value, count: count)
    }
    deinit { at.deallocate() }
}

/// Averages over the fields of a square that may lie anywhere between the pixels: cv2.getRectSubPix and cv2.resize
/// (INTER_AREA) in one step.
final class Averages {
    private let work = Room<Pixel>(128 * 64, .zero), share = Room<Float>(2 * 64 * 8, 0),
        place = Room<Int>(2 * 64 * 8, 0)

    /// k x k averages of a square with its middle at (x, y), `size` wide, in `from` with w x h pixels. Outside of it
    /// everything is like at its edge.
    func take(
        _ from: UnsafePointer<Pixel>, _ w: Int, _ h: Int, x: Float, y: Float, size: Float, _ k: Int,
        _ out: UnsafeMutablePointer<Pixel>
    ) {
        // so many pixels can lie in one field, at least with a part
        let step = size / Float(k)
        let n = Int(step.rounded(.up)) + 1
        /// Which pixels each field has, and how much of the field each of them is.
        func lay(_ start: Float, _ limit: Int, _ share: UnsafeMutablePointer<Float>, _ place: UnsafeMutablePointer<Int>)
        {
            for i in 0..<k {
                let a = start + Float(i) * step
                let b = a + step
                let first = Int(a.rounded(.down))
                for t in 0..<n {
                    let p = first + t
                    share[i * n + t] = max(0, min(b, Float(p + 1)) - max(a, Float(p))) / step
                    place[i * n + t] = max(0, min(limit - 1, p))
                }
            }
        }
        let across = share.at
        let down = share.at + 64 * 8
        let column = place.at
        let line = place.at + 64 * 8
        let work = work.at
        lay(x - size / 2, w, across, column)
        lay(y - size / 2, h, down, line)
        let top = line[0]
        let bottom = line[k * n - 1]
        for r in top...bottom {
            let s = from + r * w
            let d = work + (r - top) * k
            var i = 0
            for c in 0..<k {
                var a = s[column[i]] * across[i]
                for t in 1..<n { a += s[column[i + t]] * across[i + t] }
                d[c] = a
                i += n
            }
        }
        for r in 0..<k {
            let d = out + r * k
            for t in 0..<n {
                let s = work + (line[r * n + t] - top) * k
                let f = down[r * n + t]
                if t == 0 { for c in 0..<k { d[c] = s[c] * f } } else if f > 0 { for c in 0..<k { d[c] += s[c] * f } }
            }
        }
    }
}

/// Says which item a field of a list shows. The first step is PetitLabels' (recognizer.py): every known picture against
/// the field, both averaged over 18 x 18 fields. The second step is ours, because many items differ only in a small
/// sign or a shade: the best few again with every detail, moved to where they fit best, and two that are alike are
/// compared only where their pictures differ.
final class Matcher {
    /// The item that fits best.
    struct Answer {
        var item: Int, card = false
        var miss: Float  // how much a colour value (0...255) differs from the item's picture, on average
        var worst: Float  // how much the average colour of a small part differs, where it differs most
        var share: Float  // how much differs, compared with how much the item stands out from what is behind it
        // 1 when the field is exactly this item and not the next best one, 0 when it is in the middle between the two
        var lead: Float
        var fits: Bool { miss < 16 && worst < 20 && share < 0.4 }
        var sure: Bool { fits && lead > 0.5 }
    }

    /// How the game draws an item, measured in the example pictures. In a disc, some fish have a white veil, and a card
    /// (furniture you can learn to make) can lie with the item printed on it.
    private enum Ground: Int, CaseIterable {
        case tile, disc, veiled, card
        // of the item's whole picture, in units
        var size: Float { [69.1, 53.25, 53.25, 34.8][rawValue] }
        // the middle of what is painted in it is here, from the field's centre, to half a unit
        var middle: SIMD2<Float> { [SIMD2(0, 0.1), SIMD2(-0.2, 0.1), SIMD2(-0.2, 0.1), .zero][rawValue] }
        // how strong the dark line around it is
        var line: Float { [0, 1, 1, 0.4][rawValue] }
        /// The game draws items a little paler than the pictures we have: this much of their distance to grey (110) is
        /// left, and this is added to blue, green and red.
        var gain: Float { [0.975, 0.961, 0.961, 1][rawValue] }
        var shift: Pixel {
            [Pixel(2.1, 1.4, -0.5, 0), Pixel(3.5, 2.4, -0.2, 0), Pixel(3.5, 2.4, -0.2, 0), .zero][rawValue]
        }
        // the card is turned clockwise
        static let turn: Float = 15.7 * .pi / 180
        static func turned(_ x: Float, _ y: Float) -> SIMD2<Float> {
            SIMD2(x * cos(turn) - y * sin(turn), x * sin(turn) + y * cos(turn))
        }
        /// The colour behind the item, at a place on the card a little darker at the top.
        func colour(_ f: Field, _ y: Float) -> Pixel {
            self == .card
                ? Pixel(198, 206, 220, 0) + Pixel(16, 33, 24, 0) * max(0, min(1, (y + 9) / 22)) : Pixel(f.back, 0)
        }
    }

    private let catalogue: Catalogue, averages = Averages()
    // an item's picture gets an empty rim of two fields, room for the line around it
    private static let side = Catalogue.side, all = side * side, wide = side + 4
    init(_ catalogue: Catalogue) { self.catalogue = catalogue }

    /// What is in these fields. nil: nothing we know can be there.
    func look(_ v: Picture, _ fields: [Field], _ screen: Screen) -> [Answer?] {
        func look(_ fields: [Field], _ ground: Ground) -> [Answer?] {
            stride(from: 0, to: fields.count, by: Matcher.batch).flatMap {
                look8(v, fields[$0..<min(fields.count, $0 + Matcher.batch)], ground)
            }
        }
        var out = look(fields, screen == .bag ? .disc : .tile)
        if screen != .bag { return out }
        let cards = fields.indices.filter { out[$0]?.sure != true && isCard(v, fields[$0]) }
        for (i, a) in zip(cards, look(cards.map { fields[$0] }, .card)) {
            if var a, a.sure || a.miss < out[i]?.miss ?? .infinity {
                a.card = true
                out[i] = a
            }
        }
        let others = fields.indices.filter { out[$0]?.fits == false && out[$0]?.card == false }
        for (i, a) in zip(others, look(others.map { fields[$0] }, .veiled)) { if let a, a.sure { out[i] = a } }
        return out
    }

    /// The light rim of a card, left and right (PetitLabels' test). Half of it is enough: a wide item, a sign and the
    /// amount can lie over the rest.
    private func isCard(_ v: Picture, _ f: Field) -> Bool {
        var light = 0
        for y in -11...11 {
            for x in [-16, 16] {
                let d = Ground.turned(Float(x), Float(y))
                let p = v.at(max(0, min(v.width - 1, Int(f.x + d.x))), max(0, min(v.height - 1, Int(f.y + d.y))))
                if p[2] > 201 && p[1] > 192 { light += 1 }
            }
        }
        return light > 23
    }

    // MARK: - The items' pictures

    private let packed = Room<UInt8>(Catalogue.pictureBytes, 0),
        scratch = Room<UInt8>(compression_decode_scratch_buffer_size(COMPRESSION_LZFSE), 0)
    /// An item's picture with its rim: blue, green, red (times the cover) and cover, 0...255.
    private func picture(_ item: Int, _ out: UnsafeMutablePointer<Pixel>) {
        let n = Matcher.side
        catalogue.unpack(item, into: packed.at, UnsafeMutableRawPointer(scratch.at))
        out.update(repeating: .zero, count: Matcher.wide * Matcher.wide)
        var f = Float(255) / 63
        for y in 0..<n {
            out.advanced(by: (y + 2) * Matcher.wide + 2).withMemoryRebound(to: Float.self, capacity: n * 4) {
                vDSP_vfltu8(packed.at + y * n * 4, 1, $0, 1, vDSP_Length(n * 4))
                vDSP_vsmul($0, 1, &f, $0, 1, vDSP_Length(n * 4))
            }
        }
    }

    // MARK: - First step: all items, few numbers

    private static let k = 18
    /// The fields that count: not the corners, where the amount is, and the signs in the bag.
    private static let cells: [Int] = (0..<k * k).filter { p in
        let x = Float(p % k) + 0.5
        let y = Float(p / k) + 0.5
        return (x - 9) * (x - 9) + (y - 9) * (y - 9) < 81 && !(x > 10 && y > 13) && !(x < 5 && y < 5)
            && !(x < 5 && y > 13)
    }
    // the square around a field that is looked at, in units
    private static let values = cells.count * 4, batch = 8, room = 96

    /// A line for each value and a column for each item. So one product of two matrices compares all items with some
    /// fields.
    private struct Bank { let values: Room<Float>, energy: Room<Float>, middle: [SIMD2<Float>] }
    private lazy var bank: Bank = {
        let n = catalogue.names.count
        let k = Matcher.k
        let side = Matcher.side
        let wide = Matcher.wide
        let cells = Matcher.cells
        let values = Room<Float>(Matcher.values * n, 0)
        let picture = Room<Pixel>(wide * wide, .zero)
        let small = Room<Pixel>(k * k, .zero)
        let energy = Room<Float>(5 * n, 0)
        var middle: [SIMD2<Float>] = []
        for item in 0..<n {
            self.picture(item, picture.at)
            // The middle of what is painted, from the middle of the picture.
            var l = side
            var r = -1
            var t = side
            var b = -1
            for y in 0..<side {
                for x in 0..<side where picture.at[(y + 2) * wide + x + 2].w > 60 {
                    l = min(l, x)
                    r = max(r, x)
                    t = min(t, y)
                    b = y
                }
            }
            let m = r < 0 ? .zero : SIMD2(Float(l + r + 1 - side) / 2, Float(t + b + 1 - side) / 2)
            middle.append(m)
            averages.take(
                picture.at, wide, wide, x: Float(wide) / 2 + m.x, y: Float(wide) / 2 + m.y, size: Float(side), k,
                small.at)
            // from a plain field of the colour b it differs by own - 2 * b * mixed + b * b * mixed.w
            var own: Float = 0
            var mixed = Pixel.zero
            for (i, c) in cells.enumerated() {
                var p = small.at[c]
                p.w /= 255
                for j in 0..<4 { values.at[(i * 4 + j) * n + item] = p[j] }
                own += (p * p).sum() - p.w * p.w
                mixed += p * p.w
            }
            energy.at[item] = own
            for j in 0..<4 { energy.at[(1 + j) * n + item] = mixed[j] }
        }
        return Bank(values: values, energy: energy, middle: middle)
    }()

    private let patches = (0..<batch).map { _ in Room<Pixel>(room * room, .zero) },
        rows = Room<Float>(batch * values, 0), small = Room<Pixel>(k * k, .zero)
    private lazy var products = Room<Float>(Matcher.batch * catalogue.names.count, 0)

    /// The square around a field as numbers, a card turned upright. Gives back where the field's centre is in it.
    private func patch(_ v: Picture, _ f: Field, _ ground: Ground, _ out: UnsafeMutablePointer<Pixel>) -> SIMD2<Float> {
        let side = Matcher.room
        let half = Float(side) / 2
        if ground != .card {
            let left = max(0, min(v.width - side, Int(f.x) - side / 2))
            let top = max(0, min(v.height - side, Int(f.y) - side / 2))
            for r in 0..<side {
                out.advanced(by: r * side).withMemoryRebound(to: Float.self, capacity: side * 4) {
                    vDSP_vfltu8(v.at(left, top + r), 1, $0, 1, vDSP_Length(side * 4))
                }
            }
            return SIMD2(f.x - Float(left), f.y - Float(top))
        }
        // the picture on the card and three units around it
        for y in side / 2 - 22..<side / 2 + 22 {
            for x in side / 2 - 22..<side / 2 + 22 {
                let d = Ground.turned(Float(x) + 0.5 - half, Float(y) + 0.5 - half)
                let u = f.x + d.x - 0.5
                let w = f.y + d.y - 0.5
                let i = Int(u.rounded(.down))
                let j = Int(w.rounded(.down))
                let a = u - Float(i)
                let b = w - Float(j)
                guard i >= 0, j >= 0, i + 1 < v.width, j + 1 < v.height else { continue }
                func at(_ i: Int, _ j: Int) -> Pixel {
                    Pixel(UnsafeRawPointer(v.at(i, j)).loadUnaligned(as: SIMD4<UInt8>.self))
                }
                out[y * side + x] =
                    (at(i, j) * (1 - a) + at(i + 1, j) * a) * (1 - b) + (at(i, j + 1) * (1 - a) + at(i + 1, j + 1) * a)
                    * b
            }
        }
        return SIMD2(half, half)
    }

    private func look8(_ v: Picture, _ fields: ArraySlice<Field>, _ ground: Ground) -> [Answer?] {
        let n = catalogue.names.count
        let size = vDSP_Length(n)
        let bank = bank
        var own: [Float] = []
        var at: [SIMD2<Float>] = []
        for (line, (f, patch)) in zip(fields, patches).enumerated() {
            let centre = self.patch(v, f, ground, patch.at)
            let c = centre + ground.middle
            let back = ground.colour(f, 0)
            let row = rows.at + line * Matcher.values
            var sum = Pixel.zero
            averages.take(patch.at, Matcher.room, Matcher.room, x: c.x, y: c.y, size: ground.size, Matcher.k, small.at)
            for (i, c) in Matcher.cells.enumerated() {
                var d = small.at[c] - back
                d.w = 0
                sum += d * d
                d.w = -(d * back).sum()
                UnsafeMutableRawPointer(row + i * 4).storeBytes(of: d, as: Pixel.self)
            }
            own.append(sum.sum())
            at.append(centre)
        }
        vDSP_mmul(
            rows.at, 1, bank.values.at, 1, products.at, 1, vDSP_Length(fields.count), size, vDSP_Length(Matcher.values))
        return zip(fields, patches).enumerated().map { i, fp in
            // how much each item differs
            let (f, patch) = fp
            let b = ground.colour(f, 0)
            let miss = products.at + i * n
            var minus: Float = -2
            vDSP_vsmsa(miss, 1, &minus, &own[i], miss, 1, size)
            for (j, weight) in [1, -2 * b.x, -2 * b.y, -2 * b.z, (b * b).sum()].enumerated() {
                var w = weight
                vDSP_vsma(bank.energy.at + j * n, 1, &w, miss, 1, miss, 1, size)
            }
            var best: [(item: Int, miss: Float)] = []
            var limit = Float.infinity
            for item in 0..<n where miss[item] < limit && allowed(item, ground, f) {
                best.insert((item, miss[item]), at: best.firstIndex { $0.miss > miss[item] } ?? best.count)
                if best.count > Matcher.few { best.removeLast() }
                if best.count == Matcher.few { limit = best[Matcher.few - 1].miss }
            }
            guard let first = best.first else { return nil }
            // no more than twice as far away as the best
            return compare(best.filter { $0.miss < 4 * first.miss }.map(\.item), patch.at, at[i], f, ground)
        }
    }

    /// Clothes are never in the building list, and only furniture is on cards. In the bag the colour of the disc says
    /// how precious an item is, and of many items we know that.
    private func allowed(_ item: Int, _ ground: Ground, _ f: Field) -> Bool {
        switch ground {
        case .tile: return catalogue.kinds[item] != .clothes
        case .card: return catalogue.kinds[item] == .furniture
        case .disc, .veiled:
            if ground == .veiled, [.furniture, .clothes].contains(catalogue.kinds[item]) { return false }
            let q = catalogue.quality[item]
            if q < 0 { return true }
            let d = Lists.precious.map {
                let d = $0 - f.back
                return max(abs(d.x), abs(d.y), abs(d.z))
            }
            let near = d.min()!
            return near > 18 || d[q] == near
        }
    }

    // MARK: - Second step: a few items, all details

    private static let few = 8
    /// Which fields are looked at: 0 never, 1 always. The game lays signs, stars and the amount over the others: 2
    /// upper left, 3 upper right, 4 lower left, 5 top, 6 and 7 one and two digits more than the last one.
    private static func zone(_ x: Float, _ y: Float, _ ground: Ground) -> UInt8 {
        func near(_ a: Float, _ b: Float, _ r: Float) -> Bool { (x - a) * (x - a) + (y - b) * (y - b) < r * r }
        switch ground {
        case .tile:
            // the tile's edge, and the last digit
            let a = x / 37.5
            let b = y / 38.5
            if a * a * a * a + b * b * b * b > 1 || x > 12 && y > 13 { return 0 }
            return x > 1 && y > 13 ? 6 : x > -10 && y > 13 ? 7 : x > 12 && y < -21 ? 3 : 1
        case .disc, .veiled:
            if !near(0, 0, 27) || x > 13 && y > 8 { return 0 }  // the disc's edge, and the last digit
            if near(-17.5, -17.5, 12.5) || x < -3 && y < -20 { return 2 }
            if near(18, -15.5, 12.5) || x > 4 && y < -14 { return 3 }
            return x < -4 && y > 3 ? 4 : y < -14 ? 5 : x > 8 && y > 8 ? 6 : 1
        case .card:
            let d = Ground.turned(x, y)
            return abs(x) > 15.5 || abs(y) > 16.5 ? 0 : zone(d.x, d.y, .disc)
        }
    }
    private static func zones(_ n: Int) -> [[UInt8]] {
        Ground.allCases.map { g in
            (0..<n * n).map { i -> UInt8 in
                // so all others have neighbours
                let x = i % n
                let y = i / n
                let u = g.size / Float(n)
                let half = Float(n - 1) / 2
                if x == 0 || y == 0 || x == n - 1 || y == n - 1 { return 0 }
                return zone(g.middle.x + (Float(x) - half) * u, g.middle.y + (Float(y) - half) * u, g)
            }
        }
    }
    // with fields twice as large an item can be found that is some units away
    private static let rough = 26, zones = zones(side), roughZones = zones(rough)

    /// One item laid over a field: how it looks there, and how much each field differs from what is seen (the squares
    /// of three colours).
    private final class Laid {
        let picture = Room<Pixel>(wide * wide, .zero), model = Room<Pixel>(Matcher.all, .zero),
            miss = Room<Float>(Matcher.all, 0)
        var item = 0, total: Float = 0
        // how the colours change when the item has more contrast, and (the last number) when it is lighter
        let tone = Room<Pixel>(Matcher.all, .zero)
    }
    private let laid = (0..<few).map { _ in Laid() }, seen = Room<Pixel>(all, .zero),
        rough = Room<Pixel>(Matcher.rough * Matcher.rough, .zero)
    private let moves = Room<simd_float4x4>(all, .init()), flat = Room<Pixel>(all, .zero),
        before = Room<Pixel>(wide * wide, .zero)

    /// Where an item lies: how far from where it should be, how much larger, and how much softer its edges are than in
    /// our picture.
    private struct Lie { var move = SIMD2<Float>.zero, grow: Float = 1, soft: Float = 0 }

    /// The game's drawing of each item has a tone of its own: up to about 3 levels lighter or darker in each colour,
    /// and 3% more or less contrast. Two items can differ by little more than that. So this part of a difference counts
    /// less, as in a least squares fit that knows how large the tone usually is.
    private struct Tones {
        var light: Float = 64, both = Pixel.zero, contrast = Pixel(repeating: 640_000)
        @inline(__always) mutating func add(_ t: Pixel) {
            light += t.w * t.w
            both += t * t.w
            contrast += t * t
        }
        /// The inverse of the two by two numbers above, for each colour.
        var inverse: (light: Pixel, both: Pixel, contrast: Pixel) {
            let d = 1 / (contrast * light - both * both)
            return (contrast * d, -both * d, light * d)
        }
    }
    /// How far `b` is from what is seen in `a`: the sum of all squares, without what the item's tone explains (never
    /// more than 8 levels and 8%).
    private func far(_ a: UnsafePointer<Pixel>, _ b: Laid, _ used: [Bool]) -> Float {
        var all: Float = 0
        var tones = Tones()
        var light = Pixel.zero
        var contrast = Pixel.zero
        let m = b.model.at
        let tone = b.tone.at
        for p in 0..<Matcher.all where used[p] {
            let d = a[p] - m[p]
            let t = tone[p]
            all += (d * d).sum()
            tones.add(t)
            light += d * t.w
            contrast += d * t
        }
        let i = tones.inverse
        let x = (light * i.light + contrast * i.both).clamped(
            lowerBound: Pixel(repeating: -8), upperBound: Pixel(repeating: 8))
        let y = (light * i.both + contrast * i.contrast).clamped(
            lowerBound: Pixel(repeating: -0.08), upperBound: Pixel(repeating: 0.08))
        var r = x * x * tones.light + 2 * x * y * tones.both + y * y * tones.contrast - 2 * (x * light + y * contrast)
        r.w = 0
        return all + r.sum()
    }

    /// `at`: the field's centre in the patch.
    private func compare(
        _ items: [Int], _ patch: UnsafePointer<Pixel>, _ at: SIMD2<Float>, _ f: Field, _ ground: Ground
    ) -> Answer {
        let n = Matcher.side
        let all = Matcher.all
        let u = ground.size / Float(n)
        let seen = seen.at
        let zones = Matcher.zones[ground.rawValue]
        let c = at + ground.middle
        let back = (0..<n).map { ground.colour(f, (Float($0) - Float(n - 1) / 2) * u) }
        for (n, seen) in [(n, seen), (Matcher.rough, rough.at)] {
            averages.take(patch, Matcher.room, Matcher.room, x: c.x, y: c.y, size: ground.size, n, seen)
            for p in 0..<n * n { seen[p].w = 0 }
        }
        var fits = Array(laid.prefix(items.count))
        for (item, l) in zip(items, fits) {
            l.item = item
            picture(item, l.picture.at)
            if ground.line > 0 { outline(l.picture.at, ground.line) }
            if ground == .veiled { veil(l.picture.at, bank.middle[item].y) }
        }
        // The first one is laid where it fits best, the others at the same place, because that is where all of them
        // would be. Those that fit nearly as well there are laid for themselves.
        let plain = zones.map { $0 == 1 }
        let first = fits[0]
        let lie = lay(first, back, ground)
        first.total = far(seen, first, plain)
        for l in fits.dropFirst() {
            draw(l, lie, n, back, ground)
            l.total = far(seen, l, plain)
            if l.total - first.total < 0.8 * far(first.model.at, l, plain) {
                _ = lay(l, back, ground)
                l.total = far(seen, l, plain)
            }
        }
        for l in fits {
            for p in 0..<all {
                let d = l.model.at[p] - seen[p]
                l.miss.at[p] = (d * d).sum()
            }
        }
        // What lies over an item fits none of the candidates (of those that fit where nothing can lie). So a zone
        // counts only when at least one of them fits nearly everywhere in it.
        let core = fits.map(\.total).min()!
        let good = fits.filter { $0.total <= 1.5 * core }
        var size = [Float](repeating: 0, count: 8)
        var covered = size
        for p in 0..<all where zones[p] > 1 {
            let z = Int(zones[p])
            size[z] += 1
            if !good.contains(where: { $0.miss.at[p] < 3 * 40 * 40 }) { covered[z] += 1 }
        }
        let used = zones.map { $0 > 0 && covered[Int($0)] <= 0.015 * size[Int($0)] }
        for l in fits { l.total = far(seen, l, used) }
        fits.sort { $0.total < $1.total }
        let a = fits[0]
        var lead: Float = 1
        for b in fits.dropFirst() {
            let apart = far(a.model.at, b, used)
            let t = apart < 150 * 150 ? 0 : (b.total - a.total) / apart
            lead = min(lead, t)
        }
        // Where it differs most on average over 6 x 6 fields. Edges that don't quite fit average out, but not something
        // small that has another colour: an item that we don't know can be like one we know except for that.
        var parts = [Pixel](repeating: .zero, count: 18 * 18)
        var worst: Float = 0
        var own: Float = 0
        var sum: Float = 0
        var count: Float = 0
        for p in 0..<all where used[p] {
            var d = seen[p] - a.model.at[p]
            d.w = 1
            parts[p / n / 3 * 18 + p % n / 3] += d
            sum += a.miss.at[p]
            count += 1
            d = a.model.at[p] - back[p / n]
            own += (d * d).sum()
        }
        for y in 0..<17 {
            for x in 0..<17 {
                let q = y * 18 + x
                var s = parts[q] + parts[q + 1] + parts[q + 18] + parts[q + 19]
                if s.w >= 18 {
                    s /= s.w
                    s.w = 0
                    worst = max(worst, (s * s).sum())
                }
            }
        }
        let miss = (sum / count / 3).squareRoot()
        let share = sum / own
        worst = (worst / 3).squareRoot()
        return Answer(item: a.item, miss: miss, worst: worst, share: share, lead: lead)
    }

    /// Paints an item as the game would, on n x n fields: `flat` as sharp as our picture of it, the model as sharp as
    /// the game's.
    private func draw(_ l: Laid, _ lie: Lie, _ n: Int, _ back: [Pixel], _ ground: Ground) {
        let m = l.model.at
        let flat = flat.at
        let tone = l.tone.at
        let middle = Float(Matcher.wide) / 2 + bank.middle[l.item] - lie.move
        let grey = Pixel(110, 110, 110, 0)
        let gain = ground.gain
        let lift = ground.shift + grey * (1 - gain)
        averages.take(
            l.picture.at, Matcher.wide, Matcher.wide, x: middle.x, y: middle.y, size: Float(Matcher.side) / lie.grow, n,
            flat)
        for y in 0..<n {
            let back = back[y * Matcher.side / n]
            for p in y * n..<y * n + n {
                var c = flat[p]
                let w = c.w / 255
                c.w = 0
                var t = c - grey * w
                t.w = w
                tone[p] = t
                c = c * gain + lift * w + back * (1 - w)
                flat[p] = c
                m[p] = c
            }
        }
        if lie.soft != 0 {
            for y in 1..<n - 1 {
                for p in y * n + 1..<y * n + n - 1 { m[p] = flat[p] + Matcher.around(flat, p, n) * lie.soft }
            }
        }
    }
    /// What a field is less than the average of its neighbours.
    @inline(__always) private static func around(_ q: UnsafePointer<Pixel>, _ p: Int, _ n: Int) -> Pixel {
        (q[p - 1] + q[p + 1] + q[p - n] + q[p + n]) * 0.25 - q[p]
    }

    /// Finds out where an item fits best on what is seen, how large and how sharp, and paints it there.
    private func lay(_ l: Laid, _ back: [Pixel], _ ground: Ground) -> Lie {
        let side = Matcher.side
        let m = l.model.at
        let flat = flat.at
        let tone = l.tone.at
        let moves = moves.at
        var lie = Lie()
        let coarse = (Matcher.rough, rough.at, Matcher.roughZones[ground.rawValue], 1)
        for (n, seen, zones, rounds) in [coarse, coarse, (side, seen.at, Matcher.zones[ground.rawValue], 2)] {
            draw(l, lie, n, back, ground)
            // How the picture changes when it moves, grows or gets softer by a little: for each colour a column with
            // these four numbers. From that and from the difference follows what is missing. The tone is left out of
            // it, or an item that is a little darker would be moved to where its shadows fit better.
            var h = simd_float4x4(diagonal: SIMD4(200, 200, 5e5, n == side ? 1e4 : 1e9))
            var light = simd_float4x4()
            var contrast = simd_float4x4()
            var tones = Tones()
            let half = 0.5 * Float(n) / Float(side)
            let s = Float(side) / Float(n)
            for y in 0..<n {
                for x in 0..<n {
                    let p = y * n + x
                    guard zones[p] == 1 else { continue }
                    let a = (flat[p + 1] - flat[p - 1]) * half
                    let b = (flat[p + n] - flat[p - n]) * half
                    let g = simd_float4x4(
                        a, b, a * (Float(x - n / 2) * s) + b * (Float(y - n / 2) * s), -Matcher.around(flat, p, n)
                    ).transpose
                    let (i, j, k, _) = g.columns
                    let t = tone[p]
                    moves[p] = g
                    tones.add(t)
                    light += simd_float4x4(i * t.w, j * t.w, k * t.w, .zero)
                    contrast += simd_float4x4(i * t.x, j * t.y, k * t.z, .zero)
                    h += simd_float4x4(
                        i * i.x + j * j.x + k * k.x, i * i.y + j * j.y + k * k.y, i * i.z + j * j.z + k * k.z,
                        i * i.w + j * j.w + k * k.w)
                }
            }
            let i = tones.inverse
            for c in 0..<3 {
                let a = light[c] * i.light[c] + contrast[c] * i.both[c]
                let b = light[c] * i.both[c] + contrast[c] * i.contrast[c]
                for k in 0..<4 { h[k] -= light[c] * a[k] + contrast[c] * b[k] }
            }
            let solve = h.inverse
            for round in 0..<rounds {
                var e = SIMD4<Float>.zero
                var dl = Pixel.zero
                var dc = Pixel.zero
                for p in 0..<n * n where zones[p] == 1 {
                    let d = m[p] - seen[p]
                    let t = tone[p]
                    e += moves[p] * d
                    dl += d * t.w
                    dc += d * t
                }
                e -= light * (dl * i.light + dc * i.both) + contrast * (dl * i.both + dc * i.contrast)
                let k = solve * e
                guard k.x.isFinite else { break }
                lie.move += SIMD2(k.x, k.y).clamped(lowerBound: SIMD2(-3, -3), upperBound: SIMD2(3, 3))
                lie.grow = max(0.97, min(1.08, lie.grow + k.z))
                if n == side {
                    if round > 0 { lie.soft = max(-0.5, min(1, lie.soft + k.w)) }
                    draw(l, lie, n, back, ground)
                }
            }
        }
        return lie
    }

    /// The white veil: nothing of it 12 units above the field's centre, a little more with every line, and more than a
    /// quarter from 3 units below the centre on. Measured line by line in four pictures with two such fish, against the
    /// same fish without it. It moves a little from picture to picture.
    private func veil(_ q: UnsafeMutablePointer<Pixel>, _ middle: Float) {
        let n = Matcher.wide
        for y in 0..<n {
            let white = max(0, min(0.28, 0.222 + 0.0185 * (Float(y) + 0.5 - Float(n) / 2 - middle)))
            for p in y * n..<y * n + n { q[p] += (Pixel(repeating: q[p].w) - q[p]) * white }
        }
    }

    /// The dark line around the items in the bag, one unit wide. In the real pictures it is fully there behind the half
    /// transparent parts of some items, and not at all behind those of others: half of it is never far off.
    private func outline(_ q: UnsafeMutablePointer<Pixel>, _ strength: Float) {
        let n = Matcher.wide
        let line = Pixel(47, 75, 87, 255) / 255 * strength
        let was = before.at
        was.update(from: q, count: n * n)
        for y in 1..<n - 1 {
            for x in 1..<n - 1 {
                let p = y * n + x
                let c = was + p
                let own = c.pointee.w
                if own > 252 { continue }
                let beside = Pixel(c[1].w, c[-1].w, c[n].w, c[-n].w)
                let corner = max(max(c[n + 1].w, c[-n - 1].w), max(c[n - 1].w, c[1 - n].w))
                q[p] +=
                    line * ((1 - own / 255) * max(beside.max(), 0.6 * corner) * (own > 4 && beside.min() > 4 ? 0.5 : 1))
            }
        }
    }
}
