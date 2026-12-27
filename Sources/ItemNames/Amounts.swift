import Foundation

/// How many of an item you had when we last saw it in a list. Kept in a file, because Glen's shop does not show it.
/// Used from one thread. After the class Collection of PetitLabels (collection_view.py, AGPL-3.0).
final class Amounts {
    private struct Place {
        let tag: Tag
        var pixels: [UInt8] = [], amount: Int?
    }
    private struct Kept: Codable {
        var version = 1
        var items: [String: Int]
    }

    private let digits: Digits, file: String?
    private var items: [String: Int] = [:]
    // the list as it was in the last picture, and when that was
    private var list: [Place] = [], screen = Screen.none, seen = -Double.infinity
    // when we last read its numbers, and what they were
    private var read = -Double.infinity, sums: [String: Int] = [:]
    // the bag that is open: whether its order parts the stacks of an item, and what has counted in it
    private var isParted = false, counted = Set<String>()
    // not in the file yet; when we last wrote; whether there was a file then
    private var isNew = false, wrote = -Double.infinity, isThere = false

    /// `file`: where they are kept, nil for tests that keep nothing.
    init(_ catalogue: Catalogue, file: String?) {
        digits = Digits(catalogue)
        self.file = file
        guard let file, let data = FileManager.default.contents(atPath: file) else { return }
        isThere = true
        if let old = try? JSONDecoder().decode(Kept.self, from: data), old.version == 1 {
            items = old.items.filter { 1...9999 ~= $0.value }
        }
    }
    deinit { write() }  // the helper lets go of us when it ends

    /// How many items it knows.
    var count: Int {
        check()
        return items.count
    }
    subscript(_ name: String) -> Int? {
        check()
        return items[name]
    }

    /// Looks at a picture that was read just now. An amount counts once it was the same in two still pictures at least
    /// 0.13 s apart. `now` in seconds.
    func see(_ reading: Reading, _ view: Picture, now: Double) {
        // closed, and not just lost for a moment
        guard reading.screen != .none else {
            if now - seen > 0.3 {
                isParted = false
                counted = []
            }
            return
        }
        check()
        // they come in any order: row by row, and in a row, which goes down a little, from the left
        let tags = reading.tags.sorted { $0.y * 30 + $0.x < $1.y * 30 + $1.x }
        // after a longer time without a picture it was closed in between
        let isStill =
            reading.screen == screen && now - seen < 0.5 && tags.count == list.count
            && zip(tags, list).allSatisfy {
                $0.name == $1.tag.name && abs($0.x - $1.tag.x) < 0.5 && abs($0.y - $1.tag.y) < 0.5
            }
        seen = now
        guard isStill else {
            if reading.screen != screen {
                isParted = false
                counted = []
            }
            screen = reading.screen
            list = tags.map { Place(tag: $0) }
            read = -.infinity
            sums = [:]
            return
        }
        guard screen.isBuilding || screen == .bag, now - read >= 0.13, !list.isEmpty else { return }
        read = now
        var new: [String: Int] = [:]
        var doubtful = doubtful()
        for i in list.indices {
            let tag = list[i].tag
            let pixels = Digits.pixels(view, tag)
            if pixels != list[i].pixels {
                list[i].pixels = pixels
                list[i].amount = screen == .bag ? digits.bag(view, tag) : digits.building(view, tag)
            }
            if let amount = list[i].amount { new[tag.name, default: 0] += amount } else { doubtful.insert(tag.name) }
        }
        if screen == .bag, !isParted, isOutOfOrder() {
            isParted = true
            for name in counted {
                items[name] = nil
                isNew = true
            }
        }
        for (name, amount) in new where amount == sums[name] && amount != items[name] {
            if !isParted, !doubtful.contains(name) {
                items[name] = amount
                counted.insert(name)
                isNew = true
            }
            // it is more now, but we don't know how much
            else if let old = items[name], old < amount {
                items[name] = nil
                isNew = true
            }
        }
        sums = new
        if isNew, now - wrote >= 5 {
            wrote = now
            write()
        }
    }

    /// The items whose numbers may not be all there. In the bag an item can have several stacks, side by side: there
    /// may be one more before the first field, after the last one, and where there is something without a name. In the
    /// building list each item has only one field. So where a name comes again it is wrong in one of the places.
    private func doubtful() -> Set<String> {
        let tags = list.map(\.tag)
        let isBag = screen == .bag
        var names: Set<String> = [tags[0].name]
        var doubtful: Set<String> = isBag ? [tags[0].name, tags[tags.count - 1].name] : []
        for (a, b) in zip(tags, tags.dropFirst()) {
            if !names.insert(b.name).inserted, !isBag || a.name != b.name { doubtful.insert(b.name) }
            // 70 units further to the right, or the first one of four in the next row
            let isNext = b.y - a.y < 35 ? b.x - a.x < 100 : b.y - a.y < 100 && a.x - b.x > 175
            if isBag, !isNext { doubtful.formUnion([a.name, b.name]) }
        }
        return doubtful
    }

    /// Sorted by number, price or age the stacks of an item can be anywhere in the bag, so nobody knows whether a
    /// number is all of it. That shows when a name comes again further on, or when the numbers only ever become smaller
    /// or larger.
    private func isOutOfOrder() -> Bool {
        let names = list.map(\.tag.name)
        let amounts = list.compactMap(\.amount)
        let pairs = zip(amounts, amounts.dropFirst())
        let starts = names.indices.filter { $0 == 0 || names[$0] != names[$0 - 1] }.map { names[$0] }
        return Set(starts).count < starts.count
            || Set(amounts).count > 5 && (pairs.allSatisfy(>=) || pairs.allSatisfy(<=))
    }

    /// What is open right now counts again when it moves or is opened again.
    func forget() {
        items = [:]
        isNew = false
        isThere = false
        read = .infinity
        wrote = -.infinity
        if let file { unlink(file) }
    }

    /// "Forget" in the panel deletes the file. Then the amounts are gone here as well, and the old ones are never
    /// written again.
    private func check() { if isThere, let file, access(file, F_OK) != 0, errno == ENOENT { forget() } }

    private func write() {
        check()
        guard isNew, let file, let data = try? JSONEncoder().encode(Kept(items: items)) else { return }
        // whole or not at all. Nobody waits for the disk, which can take a while: a damaged file only means an empty
        // start
        let new = file + ".new"
        guard let f = openFile(new, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600) else { return }
        let isWhole = data.withUnsafeBytes { Darwin.write(f, $0.baseAddress, $0.count) } == data.count
        close(f)
        if isWhole, rename(new, file) == 0 {
            isNew = false
            isThere = true
        } else {
            unlink(new)
        }
    }
}

/// Reads the numbers at the items of a list, in a picture with one pixel for a unit. nil always means: not sure. After
/// PetitLabels (Quantities in collection_view.py) and MaaPetit (backpack.py), both AGPL-3.0. The digits of the bag are
/// compared with a drawing of our own.
struct Digits {
    private let catalogue: Catalogue, forms: [Form], want: [UInt8], counts: [UInt8]
    init(_ catalogue: Catalogue) {
        self.catalogue = catalogue
        (forms, want, counts) = Digits.drawn()
    }

    /// The part of the picture where the number of an item is, to see whether it has changed.
    static func pixels(_ v: Picture, _ t: Tag) -> [UInt8] {
        let x = max(0, min(v.width - 57, Int(t.x.rounded()) - 23))
        let y = Int(t.y.rounded())
        var all: [UInt8] = []
        all.reserveCapacity(28 * 228)
        for y in (y + 6..<y + 34).clamped(to: 0..<v.height) {
            all.append(contentsOf: UnsafeBufferPointer(start: v.at(x, y), count: 228))
        }
        return all
    }

    /// Whether the game's pointer is in this part of the picture, in case the game draws it itself: a yellow arrow that
    /// can hide a digit. Around a number that it makes wrong there are at least 186 pixels of just this yellow, and
    /// around that of the yellowest item 93.
    private static func hasPointer(_ v: Picture, _ xs: Range<Int>, _ ys: Range<Int>) -> Bool {
        var n = 0
        for y in ys.clamped(to: 0..<v.height) {
            for x in xs.clamped(to: 0..<v.width) {
                let p = v.at(x, y)
                if 68...86 ~= p[0], 194...225 ~= p[1], 239...252 ~= p[2] { n += 1 }
            }
        }
        return n > 130
    }

    // MARK: the building list: light digits on the plain card

    /// The parts in the colour of the digits, from the right to the left, each compared with the examples. There is
    /// room for four digits, and to see that there is no fifth.
    func building(_ v: Picture, _ t: Tag) -> Int? {
        let x = Int(t.x.rounded()) - 23
        let y = Int(t.y.rounded()) + 15
        let w = 56
        let h = 18
        guard x >= 0, y >= 0, x + w <= v.width, y + h <= v.height else { return nil }
        var light = [Bool](repeating: false, count: w * h)
        for j in 0..<h {
            for i in 0..<w {
                let p = v.at(x + i, y + j)
                light[j * w + i] = 126...186 ~= p[0] && 143...206 ~= p[1] && 149...215 ~= p[2]
            }
        }
        let parts = Digits.parts(light, w, h).filter { 11...15 ~= $0.h && $0.y >= 1 && $0.y + $0.h < h }
        guard var first = parts.last, 43...49 ~= Double(first.x) + Double(first.w) / 2 else { return nil }
        let lines = first.y..<first.y + first.h
        let end = first.x + first.w
        var number = 0
        var unit = 1
        while true {
            guard let digit = nearest(v, x + first.x, y + first.y, first.w, first.h) else { return nil }
            number += digit * unit
            unit *= 10
            guard let next = parts.last(where: { $0.x < first.x }), 8...13 ~= first.x - next.x,
                abs(next.y - lines.lowerBound) <= 1
            else { break }
            first = next
        }
        // Did we miss a digit, or is there a comma? The game keeps the corner round the number free: the five columns
        // beside it are dark. A little further away the item's picture can begin, but hardly ever with as much light in
        // two columns as the stroke of a 1 has.
        func column(_ i: Int) -> Int { i < 0 ? 0 : (first.y..<h).filter { light[$0 * w + i] }.count }
        guard (1...5).reduce(0, { $0 + column(first.x - $1) }) <= 2,
            (5...8).allSatisfy({ column(first.x - $0) + column(first.x - $0 - 1) <= 13 }), 1...9999 ~= number,
            !Digits.hasPointer(
                v, x + first.x - 24..<x + end + 12, y + lines.lowerBound - 20..<y + lines.upperBound + 18)
        else { return nil }
        return number
    }

    /// The digit of the example that is nearest to this part of the picture, if it is near enough and no other digit is
    /// nearly as near.
    private func nearest(_ v: Picture, _ x: Int, _ y: Int, _ w: Int, _ h: Int) -> Int? {
        let small = Digits.small(v, x, y, w, h)
        let examples = catalogue.block("digits").bytes
        var errors = [Float](repeating: .infinity, count: 10)
        for (n, digit) in catalogue.digit.enumerated() {
            var e: Float = 0
            for k in 0..<96 { e += abs(small[k] - Float(examples[n * 96 + k])) }
            errors[digit] = min(errors[digit], e / 96)
        }
        let order = errors.indices.sorted { errors[$0] < errors[$1] }
        return errors[order[0]] <= 28 && errors[order[1]] - errors[order[0]] >= 2 ? order[0] : nil
    }

    /// The green of this part of the picture in 8 x 12 pixels, just as cv2.resize makes them with INTER_AREA: that is
    /// how the examples were made.
    private static func small(_ v: Picture, _ x: Int, _ y: Int, _ w: Int, _ h: Int) -> [Float] {
        let shrinks = w >= 8 && h >= 12
        func shares(_ from: Int, _ to: Int) -> [[(at: Int, part: Float)]] {  // which old pixels make up each new one
            let scale = Double(from) / Double(to)
            return (0..<to).map { i in
                let a = Double(i) * scale
                let b = a + scale
                let s = Int(a)
                if shrinks {
                    return (s..<min(from, Int(b.rounded(.up)))).map {
                        ($0, Float((min(b, Double($0 + 1)) - max(a, Double($0))) / scale))
                    }
                }
                // OpenCV makes a picture bigger in this way
                let f = Double(i + 1) - Double(s + 1) / scale
                let part = Float(f <= 0 ? 0 : f - f.rounded(.down))
                return [(s, 1 - part), (min(s + 1, from - 1), part)]
            }
        }
        let across = shares(w, 8)
        let down = shares(h, 12)
        return down.flatMap { d in
            across.map { a in
                var sum: Float = 0
                for (j, u) in d { for (i, s) in a { sum += Float(v.at(x + i, y + j)[1]) * u * s } }
                return sum
            }
        }
    }

    /// The connected parts of a mask, sorted by their left edge.
    private static func parts(_ mask: [Bool], _ w: Int, _ h: Int) -> [(x: Int, y: Int, w: Int, h: Int)] {
        var rest = mask
        var found: [(x: Int, y: Int, w: Int, h: Int)] = []
        for start in 0..<w * h where rest[start] {
            var todo = [start]
            var l = w
            var r = 0
            var t = h
            var b = 0
            rest[start] = false
            while let p = todo.popLast() {
                let x = p % w
                let y = p / w
                l = min(l, x)
                r = max(r, x)
                t = min(t, y)
                b = max(b, y)
                for j in max(0, y - 1)...min(h - 1, y + 1) {
                    for i in max(0, x - 1)...min(w - 1, x + 1) where rest[j * w + i] {
                        rest[j * w + i] = false
                        todo.append(j * w + i)
                    }
                }
            }
            found.append((l, t, r - l + 1, b - t + 1))
        }
        return found.sorted { $0.x < $1.x }
    }

    // MARK: the bag: dark digits with a light rim over the picture of the item, no number when there is only one

    /// A digit for one of the nine places it can have between the pixels, in thirds. n: how many numbers are compared.
    private struct Form { let digit: Int, right: Int, down: Int, n: Int }
    /// A digit in the picture: how far each number is from what it should be, on average, and where its middle is.
    private struct Fit { let digit: Int, error: Float, x: Float, y: Float }
    private static let row = 40, rows = 12  // of a form: ten pixels, the middle one is the fifth in the sixth row

    func bag(_ v: Picture, _ t: Tag) -> Int? {
        let x = Int(t.x.rounded())
        let y = Int(t.y.rounded())
        // The list fades away at its lower edge. And the plain panel on both sides of the field must have its full
        // light: a dimmed number would look like none.
        guard x >= 40, x < v.width - 40, 20...608 ~= y,
            [-34, 34].allSatisfy({
                let p = v.at(x + $0, y)
                return p[0] > 190 && p[1] > 212 && p[2] > 216
            })
        else { return nil }
        guard !Digits.hasPointer(v, x - 6..<x + 44, y - 6..<y + 44) else { return nil }
        guard let one = best(v, t.x + 12...t.x + 26, t.y + 8...t.y + 25, within: 30) else {
            // It is a single one if nothing where the number would be looks even a little like a digit: a number that
            // is faint, larger or smaller for a moment must not count as none.
            return best(v, t.x + 17...t.x + 23, t.y + 14...t.y + 18, within: 46) == nil ? 1 : nil
        }
        func next(to f: Fit, _ step: Float) -> Fit? { best(v, f.x + step - 1...f.x + step + 1, f.y - 0.7...f.y + 0.7) }
        var number = [one]
        while number.count < 5, let f = next(to: number[0], -8) { number.insert(f, at: 0) }
        while number.count < 5, let f = next(to: number[number.count - 1], 8) { number.append(f) }
        // A single digit stands at 18.5 to 20, the last one of two at 21, the first one at 13. So we also see when we
        // have missed one.
        guard number.count < 5, number[0].digit != 0, number.count > 1 || 17...20.4 ~= one.x - t.x,
            number.allSatisfy({ f in
                f.error <= 30
                    && best(v, f.x - 1...f.x + 1, f.y - 1...f.y + 1, within: f.error + 5, except: f.digit) == nil
            })
        else { return nil }
        return number.reduce(0) { $0 * 10 + $1.digit }
    }

    /// The digit that fits best with its middle in this part of the picture. The game's own digits have errors up to
    /// 28, and where there is none, everything has more than 40.
    private func best(
        _ v: Picture, _ xs: ClosedRange<Float>, _ ys: ClosedRange<Float>, within limit: Float = 40, except: Int? = nil
    ) -> Fit? {
        var best: Fit?
        let row = Digits.row
        let size = row * Digits.rows
        want.withUnsafeBufferPointer { want in
            counts.withUnsafeBufferPointer { counts in
                for (i, form) in forms.enumerated() where form.digit != except {
                    // from the middle pixel to the digit's middle
                    let right = (Float(form.right) - 0.5) / 3
                    let down = Float(form.down) / 3
                    for y in stride(
                        from: Int((ys.lowerBound - down).rounded(.up)),
                        through: Int((ys.upperBound - down).rounded(.down)), by: 1)
                    {
                        for x in stride(
                            from: Int((xs.lowerBound - right).rounded(.up)),
                            through: Int((xs.upperBound - right).rounded(.down)), by: 1)
                        {
                            let most = Int((best?.error ?? limit) * Float(form.n))
                            var error = 0
                            for j in 0..<Digits.rows {
                                let p = v.at(x - 4, y - 5 + j)
                                let q = want.baseAddress! + i * size + j * row
                                let c = counts.baseAddress! + i * size + j * row
                                var sum: UInt16 = 0
                                // written so that the compiler takes 16 at once
                                for k in 0..<row { sum &+= UInt16((max(p[k], q[k]) &- min(p[k], q[k])) & c[k]) }
                                error += Int(sum)
                                if error > most { break }
                            }
                            if error <= most {
                                best = Fit(
                                    digit: form.digit, error: Float(error) / Float(form.n), x: Float(x) + right,
                                    y: Float(y) + down)
                            }
                        }
                    }
                }
            }
        }
        return best
    }

    /// Which fields of the drawing below are the ink of which digit: 28 x 36 for each, with room for the rim. The
    /// digit's middle is between columns 13 and 14, and in row 18.
    static func inks() -> [[Bool]] {
        var inks = [[Bool]](repeating: [Bool](repeating: false, count: 28 * 36), count: 10)
        for (line, text) in drawing.split(separator: "\n").enumerated() {
            for (i, c) in text.enumerated() where c != " " {
                let at = (4 + 2 * line) * 28 + 4 + i % 20
                if c != "▄" { inks[i / 20][at] = true }
                if c != "▀" { inks[i / 20][at + 28] = true }
            }
        }
        return inks
    }

    /// The digits as they look with one pixel for a unit. Only the digit and its rim, one unit wide, are compared; what
    /// is behind them is the picture of the item.
    private static func drawn() -> ([Form], want: [UInt8], counts: [UInt8]) {
        var forms: [Form] = []
        var want: [UInt8] = []
        var counts: [UInt8] = []
        for (digit, ink) in inks().enumerated() {
            for down in 0..<3 {
                for right in 0..<3 {
                    var n = 0
                    for y in -5...6 {
                        for x in -4...5 {
                            // field (i, j) is the middle one of the nine that this pixel covers
                            let i = 14 + 3 * x - right
                            let j = 18 + 3 * y - down
                            var isNear = false
                            var dark = 0
                            for b in -3...3 {
                                for a in -3...3
                                where a * a + b * b <= 9 && 0..<28 ~= i + a && 0..<36 ~= j + b
                                    && ink[(j + b) * 28 + i + a]
                                {
                                    isNear = true
                                    if abs(a) < 2, abs(b) < 2 { dark += 1 }
                                }
                            }
                            // from the colour of the rim to that of the digit
                            want += [
                                UInt8(203 - dark * 165 / 9), UInt8(229 - dark * 163 / 9), UInt8(234 - dark * 146 / 9),
                                0,
                            ]
                            counts += isNear ? [255, 255, 255, 0] : [0, 0, 0, 0]
                            if isNear { n += 3 }
                        }
                    }
                    forms.append(Form(digit: digit, right: right, down: down, n: n))
                }
            }
        }
        return (forms, want, counts)
    }

    /// The ten digits of the bag, three fields for a unit; a character is two of them, one above the other. From
    /// pictures of the game.
    static let drawing = """
               ▄▄▄▄▄▄                  ▄▄▄▄           ▄▄▄▄▄▄▄              ▄▄▄▄▄▄                  ▄▄▄▄▄▄     ▄▄▄▄▄▄▄▄▄▄▄▄▄▄▄▄              ▄▄▄▄▄    ▄▄▄▄▄▄▄▄▄▄▄▄  ▄          ▄▄▄▄▄▄▄              ▄▄▄▄
            ▄██████████▄          ▄▄▄███████      ▄▄███████████▄      ▄█████████████▄             ▄██████     ████████████████         ▄█████████    ██████████████████    ▄███████████▄▄      ▄██████████▄
          ▄██████████████▄     █████████████     ▀███████████████▄    ████████████████          ▄████████     ████████████████      ▄████████████    ██████████████████   ███████████████▄   ▄██████████████▄
         ▄█████▀▀  ▀▀█████▄     ████████████      ██▀▀    ▀▀██████    ▀█▀▀▀    ▀▀██████        ▄█████████     ██████               ▄██████▀                     ██████▀   █████▀    ▀█████   ██████▀   ▀██████
         ██████      ██████     ▀▀▀   ██████                ▀█████               ██████       █████▀█████     ██████              ██████                        ██████    █████      █████  ██████       █████▄
        ▄█████        █████▄          ██████                 █████              ▄█████      ▄█████  █████     ██████▄█████▄▄     ▄█████  ▄▄▄▄▄▄▄               ██████     █████▄▄ ▄▄█████▀  ██████       ██████
        ██████        ██████          ██████                █████▀         ████████▀▀      █████▀   █████     ███████████████▄   ████████████████▄            ██████       ▀███████████▀▀    ██████▄▄▄▄▄███████
        ██████        ██████          ██████              ▄█████▀          ████████▄▄    ▄█████▀    █████     ▀███▀▀▀▀▀███████▄  ██████████████████          ██████▀      ▄▄████████████▄    ▀█████████████████
        ██████        ██████          ██████           ▄██████▀            ▀▀▀▀▀██████▄ ▄█████▄▄▄▄▄▄█████▄▄▄             ██████  ██████▀    ▀██████         ▄█████▀      █████▀▀    ▀█████▄    ▀███████▀ █████▀
         █████       ▄█████           ██████         ▄██████▀                    ▀█████ ████████████████████             ██████  ██████      ▀█████        ▄█████▀      ██████        █████             ▄█████
         ██████      ██████           █████       ▄███████▀           ▄▄         ▄█████ ████████████████████  ▄▄        ▄██████  ██████      ██████        ██████       ██████       ▄█████           ▄██████
          ███████▄▄███████            █████     ▄███████████▄▄▄▄▄▄▄   ████▄▄▄▄▄▄███████            ██████    ▄█████▄▄▄████████▀   ██████▄▄▄████████       ██████        ▀██████▄▄▄▄▄███████   ▄▄▄▄▄▄▄██████▀
           ▀████████████▀             █████     ███████████████████  █████████████████             ██████    ████████████████▀     ▀█████████████▀       ██████          ▀███████████████▀    ███████████▀
             ▀███████▀▀               ▀▀▀▀▀     ▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀    ▀▀▀████████▀▀               ▀▀▀▀▀▀     ▀▀▀████████▀▀          ▀▀███████▀▀        ▀█████▀             ▀▀████████▀▀      ▀██████▀▀
        """
}
