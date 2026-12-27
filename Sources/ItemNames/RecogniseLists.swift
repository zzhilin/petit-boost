import Foundation

/// A place in a list that can hold an item: its centre, the colour behind the item (blue, green, red), and which column
/// it belongs to.
struct Field { var x: Float, y: Float, back: SIMD3<Float>, column: Int }

/// Whether a list is open, and where its fields are. The colours, places and limits are PetitLabels' (recognizer.py,
/// tuned on real pictures); what it does about its own labels in the picture is left out, because ours are never in it.
enum Lists {
    /// A colour and everything close to it.
    struct Near {
        private let low: SIMD16<UInt8>, high: SIMD16<UInt8>  // for four pixels at once
        init(_ b: Int, _ g: Int, _ r: Int, _ by: Int) {
            func four(_ by: Int, _ rest: UInt8) -> SIMD16<UInt8> {
                var v = SIMD16<UInt8>(repeating: rest)
                for (i, c) in [b, g, r].enumerated() {
                    for k in 0..<4 { v[k * 4 + i] = UInt8(max(0, min(255, c + by))) }
                }
                return v
            }
            low = four(-by, 0)
            high = four(by, 255)
        }
        @inline(__always) func has(_ p: UnsafePointer<UInt8>) -> Bool {
            let v = UnsafeRawPointer(p).loadUnaligned(as: SIMD4<UInt8>.self)
            return all(v .>= low.lowHalf.lowHalf .& v .<= high.lowHalf.lowHalf)
        }
        /// The same for four pixels in a row: -1 or 0 for each.
        @inline(__always) func has4(_ p: UnsafePointer<UInt8>) -> SIMD4<Int32> {
            let v = UnsafeRawPointer(p).loadUnaligned(as: SIMD16<UInt8>.self)
            return SIMD4<Int32>.zero.replacing(
                with: -1, where: unsafeBitCast((v .>= low) .& (v .<= high), to: SIMD4<Int32>.self) .== -1)
        }
        func count(_ v: Picture, _ x: Int, _ y: Int, _ w: Int, _ h: Int) -> Int {
            var n = 0
            for j in y..<y + h {
                let p = v.at(x, j)
                for i in 0..<w where has(p + i * 4) { n += 1 }
            }
            return n
        }
    }
    static let pitch: Float = 87
    private static let base = Near(75, 83, 90, 10), selected = Near(94, 103, 113, 12), strictBase = Near(75, 83, 90, 8),
        strictSelected = Near(94, 103, 113, 9)
    private static let paper = Near(205, 225, 230, 11), ring = Near(226, 254, 254, 14)

    // MARK: - Is a list open?

    /// The part of the picture that has the round buttons of all lists: all we look at while none is open.
    static func buttons(width w: Int) -> Area { Area(x: w - 192, y: 210, w: 158, h: 488) }

    /// Which list is open. The one that was open is looked for first.
    static func open(_ v: Picture, _ was: Screen) -> Screen {
        ([was] + [.expanded, .compact, .bag].filter { $0 != was }).first { screen in
            switch screen {
            // a row of sub-categories (plants) lifts the buttons by 43
            case .expanded: return round(v, 270) || round(v, 227)
            case .compact: return round(v, 560) || round(v, 517)
            case .bag: return search(v)
            default: return false
            }
        } ?? .none
    }

    /// Two of the three round buttons at the right side of the building list: dark, with something bright only in the
    /// middle.
    private static func round(_ v: Picture, _ y: Int) -> Bool {
        let dark = Near(42, 46, 53, 22)
        let bright = Near(216, 250, 255, 38)
        return [52, 113, 174].filter { from in
            var rim = 0
            var sign = 0
            var inside = 0
            for j in -17...17 {
                let p = v.at(v.width - from, y + j)
                // the world around a button can be as bright as its sign
                for i in -17...17 {
                    let r = i * i + j * j
                    if r >= 289 { continue }
                    if r > 121, dark.has(p + i * 4) { rim += 1 }
                    if bright.has(p + i * 4) {
                        sign += 1
                        if r < 100 { inside += 1 }
                    }
                }
            }
            return rim >= 370 && 46...210 ~= sign && Float(inside) > 0.83 * Float(sign)
        }.count >= 2
    }

    /// The magnifying glass on a pale button at the bottom of the bag, and a strip of its paper.
    private static func search(_ v: Picture) -> Bool {
        let pale = Near(205, 225, 230, 22)
        let strip = Near(205, 225, 230, 24)
        var rim = (0, 0)
        var glass = (0, 0)
        var lens = (0, 0)
        for j in -17...17 {
            let line = v.at(v.width - 58, 680 + j)
            for i in -17...17 {
                let p = line + i * 4
                let r = i * i + j * j
                let d = Float((i + 2) * (i + 2) + (j + 3) * (j + 3)).squareRoot()
                let grey = (Int(p[0]) * 1868 + Int(p[1]) * 9617 + Int(p[2]) * 4899 + 8192) >> 14
                if r > 121, r < 289 {
                    rim.1 += 1
                    if pale.has(p) { rim.0 += 1 }
                }
                if d > 6.7, d < 10 {
                    glass.1 += 1
                    if grey < 140 { glass.0 += 1 }
                }
                if d < 3.5 {
                    lens.1 += 1
                    if grey > 165 { lens.0 += 1 }
                }
            }
        }
        func share(_ n: (Int, Int)) -> Float { Float(n.0) / Float(n.1) }
        return share(rim) > 0.55 && share(glass) > 0.63 && share(lens) > 0.67
            && strip.count(v, v.width - 92, 578, 22, 53) > 380
    }

    // MARK: - The building list

    /// Whether the expanded list shows plants (the orange mark below their button): then it has a row of sub-categories
    /// and begins further down. Only on 16:9 we know where that mark is.
    static func plants(_ v: Picture) -> Bool {
        abs(v.width - 1280) <= 2 && Near(96, 213, 251, 30).count(v, 774, 284, 48, 9) > 75
    }

    /// The tiles whose item can be seen.
    static func tiles(_ v: Picture, _ screen: Screen) -> [Field] {
        // an item never reaches that far, so both sides of a tile are plain, and also its upper and lower one
        let w = v.width
        let sides = [-38, -37, -36, 35, 36, 37]
        func own(_ p: UnsafePointer<UInt8>) -> Bool { strictBase.has(p) || strictSelected.has(p) }
        var sx: Float = 69.5
        var down: [Float] = [650]
        func across() -> [Float] { (0..<40).map { sx + pitch * Float($0) }.filter { $0 >= 65 && $0 <= Float(w) - 65 } }
        if screen == .expanded {
            let plants = plants(v)
            let from = plants ? 360 : 314
            // the columns stand still, and on 16:9 we know where
            if abs(w - 1280) > 2, let x = middle(w, stride(from: from, to: 696, by: 3).map { v.at(0, $0) }, 4, own) {
                sx = x
            }
            guard
                let sy = middle(
                    696 - from, across().flatMap { x in sides.map { v.at(Int(x.rounded()) + $0, from) } }, v.row, own)
            else { return [] }
            down = (0..<10).map { Float(from) + sy + pitch * Float($0 - 1) }.filter {
                $0 >= (plants ? 393 : 350) && $0 <= 668
            }
        } else {  // one row that moves sideways
            guard let x = middle(w, sides.map { v.at(0, 650 + $0) }, 4, own) else { return [] }
            sx = x
        }
        var out: [Field] = []
        for y in down {
            for (column, x) in across().enumerated() {
                let left = Int(x.rounded())
                let top = Int(y.rounded())
                var plain = 0
                var chosen = 0
                for j in stride(from: -21, through: 21, by: 3) {
                    let p = v.at(left, top + j)
                    for i in sides {
                        if base.has(p + i * 4) { plain += 1 }
                        if selected.has(p + i * 4) { chosen += 1 }
                    }
                }
                if max(plain, chosen) * 255 > 121 * 90 {
                    out.append(
                        Field(
                            x: x, y: y, back: plain * 255 > 120 * 90 ? SIMD3(75, 83, 90) : SIMD3(95, 104, 112),
                            column: column))
                }
            }
        }
        return out
    }

    /// Where the first tile's middle is, 0..<87 from the beginning of the `tracks`: lines of n pixels, `step` bytes
    /// from one to the next, that run along sides of the tiles. There each tile is a piece of its own colour, about 50
    /// long because its corners are round, and the middles of these pieces are 87 apart. nil: no tiles.
    private static func middle(
        _ n: Int, _ tracks: [UnsafeMutablePointer<UInt8>], _ step: Int, _ own: (UnsafePointer<UInt8>) -> Bool
    ) -> Float? {
        var middles: [Float] = []
        for track in tracks {
            var from = 0  // where the piece begins; what begins or ends with the track is no whole one
            for i in 0..<n where !own(track + i * step) {
                if from > 0, 36...64 ~= i - from { middles.append(Float(from + i) / 2) }
                from = i + 1
            }
        }
        /// How far two are apart if whole tiles in between don't count.
        func apart(_ a: Float, _ b: Float) -> Float {
            let d = a - b
            return d - (d / pitch).rounded() * pitch
        }
        guard
            let most = middles.map({ m in middles.filter { abs(apart($0, m)) < 2.5 } }).max(by: { $0.count < $1.count }
            ), most.count >= 3
        else { return nil }
        let at = most[0] + most.reduce(0) { $0 + apart($1, most[0]) } / Float(most.count)
        let r = at.truncatingRemainder(dividingBy: pitch)
        return r < 0 ? r + pitch : r
    }

    // MARK: - The bag

    /// The four columns of discs are bent: so far from the right edge at line 360, and further left above and below.
    private static let bagColumns: [Float] = [360.5, 291.5, 221.5, 151.5]
    /// How a disc looks: paper just outside of its edge, none just inside. Only at the left and the right, because
    /// above and below things hang over the edge. Each line has a piece of the inner and of the outer ring on the
    /// right, and the same mirrored on the left.
    private static let arcs: [(y: Int, inner: Range<Int>, outer: Range<Int>)] = (-19..<19).map { y in
        func from(_ r: Float) -> Int {
            let h = Float(y) + 0.5
            return (0...40).first {
                let x = Float($0) + 0.5
                return x * x + h * h >= r * r
            }!
        }
        return (y, from(23)..<from(28), from(30)..<from(34))
    }
    /// The paper around the discs, as sums along each line: how many pixels of it are left of a place. So a piece of a
    /// ring is the difference of two numbers.
    private struct Paper {
        static let w = 340, h = 594, row = w + 1, top = 46
        let sums: UnsafePointer<Int32>, left: Int
        /// Where the pieces of the rings begin and end, from the middle of a disc, as steps in `sums`: for each line
        /// and ring two that count and two that are taken away.
        struct Rings {
            let steps: UnsafeMutablePointer<Int>, lines: Int
            var inner: Float = 0, outer: Float = 0
            init(_ arcs: [(y: Int, inner: Range<Int>, outer: Range<Int>)]) {
                steps = .allocate(capacity: arcs.count * 8)
                lines = arcs.count  // two of them, made once
                for (n, a) in arcs.enumerated() {
                    for (k, r) in [a.inner, a.outer].enumerated() {
                        for (i, x) in [r.upperBound, -r.lowerBound, r.lowerBound, -r.upperBound].enumerated() {
                            (steps + n * 8 + k * 4 + i).initialize(to: a.y * row + x)
                        }
                    }
                    inner += Float(2 * a.inner.count)
                    outer += Float(2 * a.outer.count)
                }
            }
        }
        /// How much a disc with its middle at the corner between four pixels looks like one, up to 1.
        @inline(__always) func score(_ x: Int, _ y: Int, _ r: Rings) -> Float {
            guard x - left >= 34, x - left <= Paper.w - 34, y - Paper.top >= 19, y - Paper.top <= Paper.h - 19 else {
                return 0
            }
            let p = sums + (y - Paper.top) * Paper.row + x - left
            var a: Int32 = 0
            var b: Int32 = 0
            var s = r.steps
            for _ in 0..<r.lines {
                a &+= p[s[0]] &+ p[s[1]] &- p[s[2]] &- p[s[3]]
                b &+= p[s[4]] &+ p[s[5]] &- p[s[6]] &- p[s[7]]
                s += 8
            }
            return Float(b) / r.outer - Float(a) / r.inner
        }
    }
    private static let whole = Paper.Rings(arcs), quick = Paper.Rings([arcs[9], arcs[19], arcs[29]])

    /// The discs whose item can be seen.
    static func discs(_ v: Picture) -> [Field] {
        withUnsafeTemporaryAllocation(of: Int32.self, capacity: Paper.row * Paper.h) { sums in
            let left = v.width - 430
            let paper = paper
            let ring = ring
            var all: Int32 = 0
            for y in 0..<Paper.h {
                let p = v.at(left, Paper.top + y)
                let s = sums.baseAddress! + y * Paper.row
                var n: Int32 = 0
                s[0] = 0
                for x in stride(from: 0, to: Paper.w, by: 4) {
                    let m = paper.has4(p + x * 4) | ring.has4(p + x * 4)
                    for k in 0..<4 {
                        n &-= m[k]
                        s[x + 1 + k] = n
                    }
                }
                all += n
            }
            guard Float(all) >= 0.18 * Float(Paper.w * Paper.h) else { return [] }
            return discs(v, Paper(sums: sums.baseAddress!, left: left))
        }
    }
    private static func discs(_ v: Picture, _ paper: Paper) -> [Field] {
        typealias Disc = (x: Int, y: Int, score: Float, column: Int)
        let whole = whole
        let quick = quick
        var starts: [Disc] = []
        var found: [Disc] = []
        for (column, from) in bagColumns.enumerated() {
            for y in stride(from: 94, through: 611, by: 3) {
                let q = Float(y - 360)
                let middle = Int(Float(v.width) - from + 0.000203 * q * q - 0.0123 * q)
                for x in stride(from: middle - 12, through: middle + 13, by: 3) where paper.score(x, y, quick) > 0.25 {
                    let s = paper.score(x, y, whole)
                    if s > 0.35 { starts.append((x, y, s, column)) }
                }
            }
        }
        for start in starts.sorted(by: { $0.score > $1.score })
        where !found.contains(where: { abs($0.x - start.x) < 34 && abs($0.y - start.y) < 40 }) {
            var best = start  // up to the top of the hill
            while true {
                let from = best
                for (i, j) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                    let s = paper.score(from.x + i, from.y + j, whole)
                    if s > best.score { best = (from.x + i, from.y + j, s, from.column) }
                }
                if best.score == from.score { break }
            }
            if best.score > 0.47, best.y >= 94, best.y <= 611 { found.append(best) }
        }
        return level(
            found.map { f in
                /// Between the pixels: where the hill's sides are equally high.
                func between(_ dx: Int, _ dy: Int) -> Float {
                    let a = paper.score(f.x - 2 * dx, f.y - 2 * dy, whole)
                    let b = paper.score(f.x + 2 * dx, f.y + 2 * dy, whole)
                    let t = 2 * f.score - a - b
                    return t > 0 ? max(-1, min(1, (b - a) / t)) : 0
                }
                return Field(
                    x: Float(f.x) + between(1, 0), y: Float(f.y) + between(0, 1), back: colour(v, f.x, f.y),
                    column: f.column)
            })
    }

    /// Left and right a disc is found to a tenth of a unit, but up and down only to one, and to four or more where
    /// signs or the list's end hide its edge. But the rows are straight, and they always go down a little to the right:
    /// line = a + b * row + c * column + d * row * column. So all discs together say it well.
    private static func level(_ fields: [Field]) -> [Field] {
        /// The row of `f`, counted from `g`, and how far `f` is from the middle of it.
        func row(_ f: Field, _ g: Field) -> (Float, Float) {
            let r = (f.y - g.y - 1.6 * Float(f.column - g.column)) / 69
            return (r.rounded(), abs(r - r.rounded()) * 69)
        }
        guard let first = fields.map({ f in (f, fields.filter { row($0, f).1 < 5 }.count) }).max(by: { $0.1 < $1.1 })?.0
        else { return [] }
        let top = (first.y - 99) / 69
        let at = fields.map { f -> SIMD4<Float> in
            let c = Float(f.column)
            let r = row(f, first).0 + top
            return SIMD4(1, r, c, r * c)
        }
        // what is usual counts as much as a few discs
        let sure: SIMD4<Float> = [0, 0.6, 16, 700]
        let usual: SIMD4<Float> = [0, 68.8, 2.05, -0.216]
        var good = fields.map { row($0, first).1 < 5 }
        var out = fields
        for _ in 0..<2 {  // the second time without those that are far off
            var m = [Float](repeating: 0, count: 20)
            for j in 0..<4 {
                m[j * 6] = sure[j]
                m[j * 5 + 4] = sure[j] * usual[j]
            }
            for (i, q) in at.enumerated() where good[i] {
                for j in 0..<4 {
                    for k in 0..<4 { m[j * 5 + k] += q[j] * q[k] }
                    m[j * 5 + 4] += q[j] * fields[i].y
                }
            }
            guard let k = solve(&m, 4) else { return fields }
            for i in out.indices {
                out[i].y = (0..<4).reduce(0) { $0 + k[$1] * at[i][$1] }
                good[i] = abs(out[i].y - fields[i].y) < 1.5
            }
        }
        // between two rows there is none. Always in the same order, line by line
        return zip(out, fields).filter { abs($0.y - $1.y) < 12 }.map(\.0).sorted { $0.y < $1.y }
    }

    /// Solves n linear equations; each line has n factors and the right side. nil when they don't say enough.
    static func solve(_ m: inout [Float], _ n: Int) -> [Float]? {
        for i in 0..<n {
            let p = (i..<n).max { abs(m[$0 * (n + 1) + i]) < abs(m[$1 * (n + 1) + i]) }!
            if abs(m[p * (n + 1) + i]) < 1e-4 { return nil }
            if p != i { for k in 0...n { m.swapAt(p * (n + 1) + k, i * (n + 1) + k) } }
            for j in 0..<n where j != i {
                let f = m[j * (n + 1) + i] / m[i * (n + 1) + i]
                for k in i...n { m[j * (n + 1) + k] -= f * m[i * (n + 1) + k] }
            }
        }
        return (0..<n).map { m[$0 * (n + 1) + n] / m[$0 * (n + 1) + $0] }
    }

    /// The discs' colours, by how precious the item is.
    static let precious: [SIMD3<Float>] = [[196, 202, 203], [186, 184, 137], [162, 128, 155], [66, 167, 205]]
    private static let shades = precious.map { Near(Int($0.x), Int($0.y), Int($0.z), 18) }
    // every second place just inside of the edge
    private static let rim: [(Int, Int)] = (-28...28).flatMap { (y: Int) -> [(Int, Int)] in
        (-28...28).filter { (x: Int) -> Bool in
            let r = x * x + y * y
            return r >= 23 * 23 && r < 28 * 28 && (x + y) % 2 == 0
        }.map { ($0, y) }
    }
    /// The colour of a disc, just inside of its edge. A wide item can cover more of that than what is left of the disc.
    /// So if enough of it has one of the four colours, only that counts. The middle one, each of blue, green and red
    /// for itself.
    private static func colour(_ v: Picture, _ x: Int, _ y: Int) -> SIMD3<Float> {
        // for each of the four, and for all: how often each number comes, and how many there are
        var n = [Int32](repeating: 0, count: 5 * 769)
        for (i, j) in rim {
            let p = v.at(x + i, y + j)
            func add(_ k: Int) {
                for c in 0..<3 { n[k * 769 + c * 256 + Int(p[c])] += 1 }
                n[k * 769 + 768] += 1
            }
            add(4)
            for (k, shade) in shades.enumerated() where shade.has(p) { add(k) }
        }
        var k = (0..<4).max { n[$0 * 769 + 768] < n[$1 * 769 + 768] }!
        if 8 * n[k * 769 + 768] < n[4 * 769 + 768] { k = 4 }
        func middle(_ c: Int) -> Float {
            var s: Int32 = 0
            for i in 0..<256 {
                s += n[k * 769 + c * 256 + i]
                if 2 * s > n[k * 769 + 768] { return Float(i) }
            }
            return 0
        }
        return SIMD3(middle(0), middle(1), middle(2))
    }
}
