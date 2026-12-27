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
    }

    /// A label, and where its middle is in the game's picture.
    struct Piece { var look: Look, x: Double, y: Double }

    /// What one window shows: labels, and the only part of the picture where they may be seen.
    struct Sheet { var area: CGRect, pieces: [Piece] = [] }

    /// The names of the items in a list, or how many you have of the one in the shop. `fits`: whether you search for
    /// this name, nil without a search.
    static func names(
        _ r: Reading, pointed: Int?, onlyPointed: Bool, fits: ((String) -> Bool)?, _ tints: [String: UInt32]
    ) -> Sheet {
        // up: how far the label is above the middle of the item
        let width = Double(r.width)
        let top = Double(r.top)
        let kind: Look.Kind
        let up: Double
        var sheet: Sheet
        switch r.screen {
        case .compact: (kind, up, sheet) = (.compact, 54, Sheet(area: CGRect(x: 0, y: 580, width: width, height: 40)))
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
                pieces: [Piece(look: Look(text: "【已拥有：\(o.amount)】", kind: .shop), x: Double(o.x), y: Double(o.y))])
        case .none: return Sheet(area: .zero)
        }
        let single = onlyPointed && fits == nil
        for (i, tag) in r.tags.enumerated() where !single || i == pointed {
            var look = Look(text: tag.name, kind: single ? .single : kind, tint: tints[tag.name])
            if !single, look.text.hasPrefix("创想卡·") { look.text.removeFirst(2) }  // "卡·" is enough
            look.state =
                fits?(tag.name) == true
                ? .found : i == pointed ? .pointed : fits != nil && look.tint == nil ? .passed : .plain
            sheet.pieces.append(Piece(look: look, x: Double(tag.x), y: Double(tag.y) - up))
        }
        return sheet
    }

    /// The line over the list while you search.
    static func summary(_ typed: String, hits: Int, _ r: Reading) -> Sheet {
        line("查找  \(typed)   ·   本屏 \(hits) 个    Control-F", at: r.screen == .compact ? 461 : 176, Double(r.width))
    }

    /// A short word in the upper part of the picture. The search field has its place below it.
    static func word(_ text: String, width: Double) -> Sheet { line(text, at: 54, width) }

    private static func line(_ text: String, at y: Double, _ width: Double) -> Sheet {
        Sheet(
            area: CGRect(x: width / 2 - 280, y: y - 13, width: 560, height: 26),
            pieces: [Piece(look: Look(text: text, kind: .line), x: width / 2, y: y)])
    }

    /// The tag whose item is at this place, in units.
    static func tag(at x: Double, _ y: Double, _ reading: Reading) -> Int? {
        let reach = reading.screen == .bag ? 31.0 : 41
        return reading.tags.firstIndex { abs(x - Double($0.x)) < reach && abs(y - Double($0.y)) < reach }
    }

    /// A label as a small picture. `box`: its place around the middle of the bar, in units.
    struct Drawn { let image: CGImage, box: CGRect, width: Double }

    /// `scale`: pixels for one unit.
    static func draw(_ look: Look, scale: Double) -> Drawn? {
        let height: Double
        let widest: Double
        let largest: Double  // of the bar, and of the letters
        switch look.kind {
        case .compact: (height, widest, largest) = (18, 83, 11.5)
        case .expanded: (height, widest, largest) = (14, 83, 10.5)
        case .bag: (height, widest, largest) = (13, 66, 10)
        case .shop: (height, widest, largest) = (23, 180, 15)
        case .single: (height, widest, largest) = (20, 164, 13.5)
        case .line: (height, widest, largest) = (24, 540, 12)
        }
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

        let letters = min(largest, (widest - 5) / Double(max(look.text.count, 1)))  // smaller for long names
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(
                string: look.text,
                attributes: [
                    .font: CTFontCreateWithName("PingFangSC-Semibold" as CFString, letters, nil),
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): colour(ink),
                ]))
        let length = CTLineGetTypographicBounds(line, nil, nil, nil)
        let width = min(widest, look.kind == .line ? length + 32 : max(27, length + 7))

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
            CGPath(roundedRect: r, cornerWidth: corner, cornerHeight: corner, transform: nil)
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
        // the middle of this font's Chinese letters is so far above their line
        c.textPosition = CGPoint(x: -length / 2, y: 0.36 * letters)
        CTLineDraw(line, c)
        return c.makeImage().map {
            Drawn(
                image: $0,
                box: CGRect(x: box.minX, y: box.minY, width: Double(across) / scale, height: Double(down) / scale),
                width: width)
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
            catalogue.tints)
        return picture(
            finder.isOn(reading) ? [names, summary(finder.typed, hits: names.hits, reading)] : [names],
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
        for sheet in sheets where !sheet.pieces.isEmpty {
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
        label.zPosition = look.state == .found || look.state == .pointed ? 1 : 0  // these may touch their neighbours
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
        let answer = Catalogue.matches(name, pinyin[name] ?? "", typed)
        known[name] = answer
        return answer
    }
}
