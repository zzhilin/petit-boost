import AppKit
import CoreText

/// How the names look: places, sizes, colours. No windows here, so tests can draw everything into a picture. All
/// measures and colours come from PetitLabels (the class Paint in Labels.cs, https://github.com/SproutNan/PetitLabels,
/// AGPL-3.0-only). They are in units.
enum Labels {
    /// What a label looks like. Labels that look the same share one small picture, which is drawn once.
    struct Look: Hashable {
        // single: the only label, so it can be bigger. line: words of our own
        enum Kind { case compact, expanded, bag, shop, single, line }
        enum State { case plain, pointed, found, passed }  // passed: you search for something else
        var text: String, kind: Kind, state = State.plain
        var tint: UInt32? = nil  // the colour of a bud or a flower
        var language = Language.chinese  // of the text: it decides about the font
        var isOnTop: Bool { state == .found || state == .pointed }  // these may touch their neighbours
    }

    /// A label, and where its middle is in the game's picture.
    struct Piece { var look: Look, x: Double, y: Double }

    /// What one window shows: labels, and the only part of the picture where they may be seen.
    struct Sheet { var area: CGRect, pieces: [Piece] = [] }

    /// The names of the items in a list, or how many you have of the one in the shop. `fits`: whether you search for
    /// this name, nil without a search.
    static func names(
        _ r: Reading, pointed: Int?, onlyPointed: Bool, fits: ((String) -> Bool)?, _ catalogue: Catalogue
    ) -> Sheet {
        // up: how far the label is above the middle of the item
        let width = Double(r.width)
        let top = Double(r.top)
        let kind: Look.Kind
        let up: Double
        let language = catalogue.language
        var sheet: Sheet
        switch r.screen {
        case .compact:
            // names in two lines and their arrows reach further down
            let height = language == .chinese ? 40.0 : 52
            (kind, up, sheet) = (.compact, 54, Sheet(area: CGRect(x: 0, y: 580, width: width, height: height)))
        // the first row's names begin above the list
        case .expanded:
            (kind, up, sheet) = (
                .expanded, 43.5, Sheet(area: CGRect(x: 0, y: top - 11, width: width, height: 657 - top))
            )
        case .bag: (kind, up, sheet) = (.bag, 34.2, Sheet(area: CGRect(x: width - 460, y: 46, width: 424, height: 550)))
        case .shop:
            guard let o = r.offer, o.amount > 0 else { return Sheet(area: .zero) }
            return Sheet(
                area: CGRect(x: width / 2 - 302, y: 475, width: 604, height: 198),  // all of Glen's words
                pieces: [
                    Piece(
                        look: Look(text: language.say(.owned, "\(o.amount)"), kind: .shop, language: language),
                        x: Double(o.x), y: Double(o.y))
                ])
        case .none: return Sheet(area: .zero)
        }
        let single = onlyPointed && fits == nil
        for (i, tag) in r.tags.enumerated() where !single || i == pointed {
            guard let name = catalogue.shown(tag.name) else { continue }
            var look = Look(
                text: name, kind: single ? .single : kind, tint: catalogue.tints[tag.name], language: language)
            if !single, look.text.hasPrefix(Catalogue.card) { look.text.removeFirst(2) }  // "卡·" is enough
            look.state =
                fits?(tag.name) == true
                ? .found : i == pointed ? .pointed : fits != nil && look.tint == nil ? .passed : .plain
            sheet.pieces.append(Piece(look: look, x: Double(tag.x), y: Double(tag.y) - up))
        }
        return sheet
    }

    /// The line over the list while you search.
    static func summary(_ typed: String, hits: Int, _ r: Reading, _ language: Language) -> Sheet {
        let text =
            language == .chinese
            ? "查找  \(typed)   ·   本屏 \(hits) 个    Control-F"
            : "\(language.say(.find)):  \(typed)   ·   \(hits)    Control-F"
        return line(text, at: r.screen == .compact ? 461 : 176, Double(r.width), language)
    }

    /// A short word in the upper part of the picture. The search field has its place below it.
    static func word(_ text: String, width: Double, _ language: Language = .chinese) -> Sheet {
        line(text, at: 54, width, language)
    }

    private static func line(_ text: String, at y: Double, _ width: Double, _ language: Language) -> Sheet {
        Sheet(
            area: CGRect(x: width / 2 - 280, y: y - 13, width: 560, height: 26),
            pieces: [Piece(look: Look(text: text, kind: .line, language: language), x: width / 2, y: y)])
    }

    /// The tag whose item is at this place, in units.
    static func tag(at x: Double, _ y: Double, _ reading: Reading) -> Int? {
        let reach = reading.screen == .bag ? 31.0 : 41
        return reading.tags.firstIndex { abs(x - Double($0.x)) < reach && abs(y - Double($0.y)) < reach }
    }

    /// A label as a small picture. `box`: its place around the middle of the bar, in units.
    struct Drawn { let image: CGImage, box: CGRect, width: Double }

    /// The least height and the greatest width of a bar, and its largest letters.
    private static func room(_ look: Look) -> (least: Double, widest: Double, largest: Double) {
        // names in other languages are longer: the one under the pointer gets the room to be read whole
        let isWide = look.language != .chinese && look.state == .pointed
        switch look.kind {
        case .compact: return (18, isWide ? 164 : 83, 11.5)
        case .expanded: return (14, isWide ? 164 : 83, 10.5)
        case .bag: return (13, isWide ? 164 : 66, 10)
        case .shop: return (23, 180, 15)
        case .single: return (20, 164, 13.5)
        case .line: return (24, 540, 12)
        }
    }
    /// Whether this name is so long that its end is missing.
    static func isCut(_ look: Look) -> Bool {
        let (_, widest, largest) = room(look)
        return Text(look, widest: widest, largest: largest, colour(0)).isCut
    }

    /// `scale`: pixels for one unit.
    static func draw(_ look: Look, scale: Double) -> Drawn? {
        let (least, widest, largest) = room(look)
        var back: UInt32 = 0xef2b_2f2b
        var ink: UInt32 = 0xffff_fae3
        var edge: UInt32 = 0x7ed9_c995
        switch look.state {
        case .plain: break
        case .pointed:
            back = 0xfdff_da74
            ink = 0xff41_2c19
            edge = 0xf5ff_f4c0
        case .found:
            back = 0xffff_e052
            ink = 0xff35_2712
        case .passed: ink = 0xafe7_e7dc
        }
        if look.kind == .shop {
            back = 0xff1a_5953
            ink = 0xffff_fddc
        }
        if look.kind == .line {
            back = 0xeb24_2e2f
            ink = 0xffff_e27a
        }
        if let t = look.tint {
            back = 0xff00_0000 | t
            ink = (t >> 16 & 255) * 299 + (t >> 8 & 255) * 587 + (t & 255) * 114 > 143_000 ? 0xff21_1e21 : 0xffff_ffff
        }

        let text = Text(look, widest: widest, largest: largest, colour(ink))
        let width = min(widest, look.kind == .line ? text.width + 32 : max(27, text.width + 7))
        let height = max(least, text.height)

        let bar = CGRect(x: -width / 2, y: -height / 2, width: width, height: height)
        let framed = look.state == .found || look.state == .pointed && look.tint != nil
        var box = bar.insetBy(dx: framed ? -4 : -1, dy: framed ? -4 : -2)
        if look.state == .found { box.size.height += 8 }  // for the arrow
        let across = Int((box.width * scale).rounded(.up))
        let down = Int((box.height * scale).rounded(.up))
        guard across > 0, down > 0,
            let c = CGContext(
                data: nil, width: across, height: down, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        // units from the middle of the bar, downwards
        c.translateBy(x: 0, y: Double(down))
        c.scaleBy(x: scale, y: -scale)
        c.translateBy(x: -box.minX, y: -box.minY)

        func round(_ r: CGRect, _ corner: Double) -> CGPath {
            let corner = text.lines.count > 1 ? min(corner, 8) : corner
            return CGPath(roundedRect: r, cornerWidth: corner, cornerHeight: corner, transform: nil)
        }
        func fill(_ path: CGPath, _ with: UInt32) {
            c.addPath(path)
            c.setFillColor(colour(with))
            c.fillPath()
        }
        func stroke(_ path: CGPath, _ with: UInt32, _ thick: Double) {
            c.addPath(path)
            c.setStrokeColor(colour(with))
            c.setLineWidth(thick)
            c.strokePath()
        }
        if framed {
            let frame = round(bar.insetBy(dx: -1.1, dy: -1.1), 0.48 * height)
            stroke(frame, 0xff38_2712, 3.9)
            stroke(frame, 0xffff_f05c, 2)
        }
        if look.state == .found {  // points at the item without covering it
            let arrow = CGMutablePath()
            let y = height / 2 + 6
            arrow.addLines(between: [CGPoint(x: -5, y: y), CGPoint(x: 5, y: y), CGPoint(x: 0, y: y + 5)])
            fill(arrow, 0xffff_ee5c)
        }
        if look.kind == .line {
            fill(round(bar, height / 2), back)
        } else {
            // The first two take the place of what is there instead of mixing with it: nothing is, and it takes a third
            // of the time.
            // its shadow
            c.setBlendMode(framed ? .normal : .copy)
            fill(round(bar.offsetBy(dx: 0, dy: 1), 0.42 * height), 0x401c_150c)
            c.setBlendMode(.copy)
            fill(round(bar, 0.42 * height), back)
            c.setBlendMode(.normal)
            stroke(round(bar, 0.42 * height), edge, max(0.7 / scale, 0.52))
        }
        c.setShouldSmoothFonts(false)  // that is for text on something solid
        c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for line in text.lines {
            c.textPosition = CGPoint(x: -line.width / 2, y: line.y)
            CTLineDraw(line.line, c)
        }
        return c.makeImage().map {
            Drawn(
                image: $0,
                box: CGRect(
                    x: box.minX, y: box.minY + text.down, width: Double(across) / scale, height: Double(down) / scale),
                width: width)
        }
    }

    /// The letters of a label, in one line or two.
    struct Text {
        var lines: [(line: CTLine, width: Double, y: Double)] = []  // y: of the letters' foot, from the middle down
        var width = 0.0, height = 0.0  // of the bar, 0 when the usual one is enough
        var down = 0.0  // so far below its usual place
        var isCut = false  // not all of the name has room

        /// Smaller letters for a long name. In languages with long words they don't get smaller than what can still be
        /// read: then the name goes on in a second line, and what doesn't fit there either ends with three dots.
        init(_ look: Look, widest: Double, largest: Double, _ ink: CGColor) {
            let l = look.language
            func line(_ text: String, _ size: Double) -> CTLine {
                CTLineCreateWithAttributedString(
                    NSAttributedString(
                        string: text,
                        attributes: [
                            .font: l.font(size), NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink,
                        ]))
            }
            func length(_ line: CTLine) -> Double { CTLineGetTypographicBounds(line, nil, nil, nil) }
            // how far the letters' middle is above their foot
            func middle(_ size: Double) -> Double { l.isDense ? 0.36 * size : CTFontGetCapHeight(l.font(size)) / 2 }

            if l == .chinese {
                let size = min(largest, (widest - 5) / Double(max(look.text.count, 1)))
                let all = line(look.text, size)
                width = length(all)
                lines = [(all, width, middle(size))]
                return
            }
            let room = widest - (look.kind == .line ? 32 : 7)
            let least = look.kind == .line ? 6 : min(largest, 7.5)
            /// The largest letters with which all these lines fit. Not simply in proportion: the smaller the letters, the
            /// wider the system's font sets them.
            func fitting(_ texts: [String], _ most: Double) -> Double {
                var size = most
                for _ in 0..<4 {
                    let long = texts.map { length(line($0, size)) }.max() ?? 0
                    if long <= room { break }
                    size *= room / long * 0.999
                }
                return size
            }
            let one = fitting([look.text], largest)
            if one >= least || look.kind == .line || look.kind == .shop {
                let size = max(one, 4)
                let all = line(look.text, size)
                width = length(all)
                lines = [(all, width, middle(size))]
                return
            }
            // where the two lines are most alike in length
            let words = look.text.split(separator: " ").map(String.init)
            let typesetter = CTTypesetterCreateWithAttributedString(
                NSAttributedString(string: look.text, attributes: [.font: l.font(least)]))
            var parts = (1..<max(words.count, 1)).map {
                (words[..<$0].joined(separator: " "), words[$0...].joined(separator: " "))
            }
            let at = CTTypesetterSuggestLineBreak(typesetter, 0, room)
            let all = look.text as NSString
            if at < all.length {
                parts.append(
                    (
                        all.substring(to: at).trimmingCharacters(in: .whitespaces),
                        all.substring(from: at).trimmingCharacters(in: .whitespaces)
                    ))
            }
            func worst(_ p: (String, String)) -> Double { max(length(line(p.0, largest)), length(line(p.1, largest))) }
            guard let best = parts.min(by: { worst($0) < worst($1) }) else {
                // one word that is only a hair too long, for example in Thai
                let all = line(look.text, one)
                width = length(all)
                lines = [(all, width, middle(one))]
                return
            }
            let size = max(6.3, fitting([best.0, best.1], largest * 0.85))
            let step = size * (l == .thai ? 1.35 : 1.12)
            for (text, y) in [(best.0, -step / 2), (best.1, step / 2)] {
                let whole = line(text, size)
                let isWhole = length(whole) <= room + 0.01
                let part = isWhole ? whole : CTLineCreateTruncatedLine(whole, room, .end, line("…", size)) ?? whole
                if !isWhole { isCut = true }
                lines.append((part, length(part), y + middle(size)))
            }
            width = lines.map(\.width).max()!
            height = 2 * step + 2.5
            // The bar grows downwards, onto its own item: above it are the numbers of the row before.
            down = max(0, height / 2 - 9.3)
        }
    }

    private static func colour(_ argb: UInt32) -> CGColor {
        CGColor(
            srgbRed: Double(argb >> 16 & 255) / 255, green: Double(argb >> 8 & 255) / 255,
            blue: Double(argb & 255) / 255, alpha: Double(argb >> 24) / 255)
    }

    /// Everything there is to see over a list, for tests: `scale` pixels for one unit, transparent where nothing is.
    /// `pointed`: which of the tags the pointer is on.
    static func picture(
        _ reading: Reading, scale: Double, pointed: Int?, onlyPointed: Bool, search: String, _ catalogue: Catalogue
    ) -> CGImage? {
        let finder = NameSearch(catalogue)
        finder.typed = search
        let names = names(
            reading, pointed: pointed, onlyPointed: onlyPointed, fits: finder.isOn(reading) ? finder.fits : nil,
            catalogue)
        return picture(
            finder.isOn(reading)
                ? [names, summary(finder.typed, hits: names.hits, reading, catalogue.language)] : [names],
            width: reading.width, scale: scale)
    }

    /// As the windows show it on a display with two pixels for a point.
    static func picture(_ sheets: [Sheet], width: Int, scale: Double) -> CGImage? {
        let frame = NSRect(x: 0, y: 0, width: Double(width) * scale / 2, height: 360 * scale)
        guard
            let c = CGContext(
                data: nil, width: Int(frame.width * 2), height: Int(frame.height * 2), bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        c.scaleBy(x: 2, y: 2)
        for var sheet in sheets where !sheet.pieces.isEmpty {
            // a picture is drawn in this order, only a window looks at which one is on top
            sheet.pieces = sheet.pieces.filter { !$0.look.isOnTop } + sheet.pieces.filter(\.look.isOnTop)
            let board = LabelBoard()
            let place = sheet.place(over: frame)
            board.show(sheet, over: frame, pixels: 2)
            c.saveGState()
            c.clip(to: place)
            c.translateBy(x: place.minX, y: place.minY)
            board.layer.render(in: c)
            c.restoreGState()
        }
        return c.makeImage()
    }
}

extension Labels.Sheet {
    var hits: Int { pieces.count { $0.look.state == .found } }
    /// Where its window belongs: whole points, the game's picture is at `frame`.
    func place(over frame: NSRect) -> NSRect {
        let unit = frame.height / 720
        return NSRect(
            x: frame.minX + area.minX * unit, y: frame.maxY - area.maxY * unit, width: area.width * unit,
            height: area.height * unit
        ).integral
    }
}

/// The labels in one window. Each is drawn once. While the list scrolls, only their places change. Main thread only.
final class LabelBoard {
    let layer = CALayer()
    private var drawn: [Labels.Look: Labels.Drawn] = [:], shown: [Labels.Look: [CALayer]] = [:]
    private var scale = 0.0  // pixels for one unit

    /// `frame`: where the game's picture is, in points. `pixels`: for one point.
    func show(_ sheet: Labels.Sheet, over frame: NSRect, pixels: Double) {
        let unit = frame.height / 720
        let width = frame.width / unit
        let place = sheet.place(over: frame)
        // nothing glides or fades
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if unit * pixels != scale {
            scale = unit * pixels
            clear()
        }
        layer.bounds.size = place.size
        var old = shown
        shown = [:]
        for piece in sheet.pieces {
            guard let d = drawn[piece.look] ?? Labels.draw(piece.look, scale: scale) else { continue }
            drawn[piece.look] = d
            let label = old[piece.look]?.popLast() ?? add(piece.look, d, pixels)
            let x = max(min(piece.x, width - d.width / 2 - 1), d.width / 2 + 1)  // stays in the picture
            // On whole pixels, so that the letters stay sharp.
            label.position = CGPoint(
                x: (((x + d.box.minX) * unit + frame.minX - place.minX) * pixels).rounded() / pixels,
                y: ((frame.maxY - (piece.y + d.box.maxY) * unit - place.minY) * pixels).rounded() / pixels)
            shown[piece.look, default: []].append(label)
        }
        old.values.joined().forEach { $0.removeFromSuperlayer() }
        // each takes about 100 KB on a 5K display
        if drawn.count > 3 * shown.count { drawn = drawn.filter { shown[$0.key] != nil } }
    }

    func clear() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        shown.values.joined().forEach { $0.removeFromSuperlayer() }
        shown = [:]
        drawn = [:]
    }

    private func add(_ look: Labels.Look, _ d: Labels.Drawn, _ pixels: Double) -> CALayer {
        let label = CALayer()
        label.contents = d.image
        label.contentsScale = pixels
        label.anchorPoint = .zero
        label.bounds.size = CGSize(width: Double(d.image.width) / pixels, height: Double(d.image.height) / pixels)
        label.zPosition = look.isOnTop ? 1 : 0
        layer.addSublayer(label)
        return label
    }
}

/// What you search for in the building list. Remembers its answers, because the same names come with every picture.
final class NameSearch {
    var typed = "" {
        didSet {
            typed = typed.trimmingCharacters(in: .whitespaces)
            if typed != oldValue { known = [:] }
        }
    }
    private let catalogue: Catalogue
    private lazy var pinyin = Dictionary(
        zip(catalogue.names, catalogue.pinyin), uniquingKeysWith: { first, _ in first })
    private var known: [String: Bool] = [:]
    init(_ catalogue: Catalogue) { self.catalogue = catalogue }

    func isOn(_ r: Reading) -> Bool { !typed.isEmpty && r.screen.isBuilding }
    func fits(_ name: String) -> Bool {
        if let answer = known[name] { return answer }
        let answer = catalogue.fits(name, pinyin[name] ?? "", typed)
        known[name] = answer
        return answer
    }
}
