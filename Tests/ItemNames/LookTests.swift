import AppKit

/// How the names look, and their windows. Everything is drawn into pictures, nothing comes onto a display or takes the
/// keyboard, and no key is asked for.
extension NameTests {
    /// A drawn picture. All places are in units, colours are 0xaarrggbb.
    private struct Seen {
        let scale: Double, width: Int, height: Int
        private var pixels: [UInt8]
        init(_ image: CGImage?, _ scale: Double) throws {
            guard let image else { throw CocoaError(.featureUnsupported) }
            self.scale = scale
            width = image.width
            height = image.height
            pixels = .init(repeating: 0, count: width * height * 4)
            CGContext(
                data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.draw(
                    image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        /// Whether this place has this colour, or nearly.
        func has(_ colour: UInt32, _ x: Double, _ y: Double) -> Bool {
            let at = (Int(y * scale) * width + Int(x * scale)) * 4
            let alpha = Int(colour >> 24)
            let parts = [16, 8, 0].map { Int(colour >> $0 & 255) * alpha / 255 } + [alpha]
            return parts.enumerated().allSatisfy { abs(Int(pixels[at + $0]) - $1) < 4 }
        }
        /// The smallest part with everything there is to see.
        var box: CGRect {
            var all = CGRect.null
            for y in 0..<height {
                for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 0 {
                    all = all.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
            return all.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
        }
    }

    /// An open list full of furniture, moved up by some units. Three of them are lamps (deng), and there are other
    /// things.
    private static func list(_ c: Catalogue, up: Double = 0) -> Reading {
        var r = Reading()
        r.screen = .expanded
        let furniture = c.names.indices.filter { c.kinds[$0] == .furniture }
        let lamps = furniture.filter { c.matches($0, "deng") }
        let others = furniture.filter { !c.matches($0, "deng") }
        for i in 0..<56 {
            r.tags.append(
                Tag(
                    x: Float(69.5 + 87 * Double(i % 14)), y: Float(378.4 + 87 * Double(i / 14) - up),
                    name: c.names[i % 20 == 5 ? lamps[i / 20] : others[i]]))
        }
        return r
    }

    static func nameLabels(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        func seen(_ r: Reading, _ pointed: Int? = nil, only: Bool = false, search: String = "") throws -> Seen {
            try Seen(Labels.picture(r, scale: 2, pointed: pointed, onlyPointed: only, search: search, c), 2)
        }
        /// Next to the letters, which leave 3.5 units free at both ends.
        func bar(_ s: Seen, _ x: Double, _ y: Double, _ text: String, _ kind: Labels.Look.Kind, _ colour: UInt32)
            -> Bool
        {
            let half = Labels.draw(Labels.Look(text: text, kind: kind), scale: 2)!.width / 2
            return s.has(colour, x - half + 2, y) && s.has(colour, x + half - 2, y)
        }
        let dark: UInt32 = 0xef2b_2f2b
        let light: UInt32 = 0xfdff_da74
        let gold: UInt32 = 0xffff_e052
        let all = list(c)
        let a = try seen(all, 16)
        check(
            all.tags.enumerated().allSatisfy {
                bar(a, Double($1.x), Double($1.y) - 43.5, $1.name, .expanded, $0 == 16 ? light : dark)
            },
            "every item has its bar above it, that of the item under the pointer is light")
        check(abs(a.box.minY - (378.4 - 43.5 - 7.3)) < 0.6, "exactly where PetitLabels has them: \(a.box.minY)")
        check(
            all.tags.allSatisfy {
                a.has(0, Double($0.x), Double($0.y)) && a.has(0, Double($0.x) + 30, Double($0.y) + 30)
            }, "nothing lies on the items and their numbers")
        let only = try seen(all, 16, only: true)
        let one = all.tags[16]
        check(
            bar(only, Double(one.x), Double(one.y) - 43.5, one.name, .single, light) && only.box.height < 25
                && only.box.width < 170, "or only that one has one, and a bigger one")
        check(try seen(all, only: true).box.isNull, "and there is nothing when the pointer is somewhere else")

        // The first row, `y` is its middle: its names are whole as long as nothing is scrolled. When it is on its way
        // under the header, they go with it, but are never on the header.
        for (top, y, whole) in [(312.0, 356.0, true), (312, 350.4, false), (360, 404, true), (360, 393.4, false)] {
            var r = list(c, up: 378.4 - y)
            r.top = Float(top)
            let box = try seen(r).box
            let bar = y - 43.5 - 7.3
            let end = top - 11
            check(
                whole ? abs(box.minY - bar) < 0.6 : bar < end - 1 && box.minY >= end && box.minY < end + 1,
                "the names of a first row at \(y) are \(whole ? "whole" : "cut off at the header"): \(box.minY)")
        }
        let widest = c.names.map { Labels.draw(Labels.Look(text: $0, kind: .expanded), scale: 1)!.width }.max()!
        check(
            widest <= 83, "the longest names get smaller letters, so that no bar touches the next one: \(widest) of 87")
        let name = all.tags[0].name
        let end = Labels.draw(Labels.Look(text: name, kind: .compact), scale: 1)!.width / 2 + 1
        var edge = Reading()
        edge.screen = .compact
        edge.tags = [Tag(x: 20, y: 654, name: name), Tag(x: 1262, y: 654, name: name)]
        let ends = try seen(edge)
        check(
            bar(ends, end, 600, name, .compact, dark) && bar(ends, 1280 - end, 600, name, .compact, dark),
            "at the edge of the picture a name moves in")

        // The search.
        let hits = [5, 25, 45].map { all.tags[$0] }
        let d = try seen(all, search: "deng")
        check(
            all.tags.allSatisfy { t in
                bar(d, Double(t.x), Double(t.y) - 43.5, t.name, .expanded, hits.contains(t) ? gold : dark)
            }, "what was found is golden")
        check(hits.allSatisfy { d.has(0xffff_ee5c, Double($0.x), Double($0.y) - 43.5 + 15) }, "and has an arrow")
        check(
            d.box.minY > 163 && d.box.minY < 165 && d.has(0xeb24_2e2f, 640, 176 + 10),
            "the line with their number is over the list")
        check(try seen(all, search: " ").box == a.box, "an empty search is none")

        // Flowers, the bag and the shop.
        let flower = c.names.first { c.tints[$0] != nil }!
        let tint = 0xff00_0000 | c.tints[flower]!
        edge.tags = [Tag(x: 640, y: 654, name: flower)]
        check(
            try bar(seen(edge), 640, 600, flower, .compact, tint)
                && bar(seen(edge, 0), 640, 600, flower, .compact, tint),
            "a flower has its own colour, also under the pointer")
        var bag = Reading()
        bag.screen = .bag
        bag.tags = [Tag(x: 900, y: 94, name: "创想卡·绒绒小雪怪"), Tag(x: 1100, y: 610, name: "果香鱼壶")]
        let b = try seen(bag, search: "deng")
        check(
            bar(b, 900, 59.8, "卡·绒绒小雪怪", .bag, dark) && bar(b, 1100, 575.8, "果香鱼壶", .bag, dark) && b.box.minY > 52,
            "in the bag the names are above the items too, and there is no search")
        var shop = Reading()
        shop.screen = .shop
        shop.offer = .init(name: "床", amount: 2, x: 640, y: 560)
        check(try bar(seen(shop), 640, 560, "【已拥有：2】", .shop, 0xff1a_5953), "in the shop it says how many you have")
        shop.offer!.amount = 0
        check(try seen(shop).box.isNull, "but not when you have none")
        check(
            Labels.tag(at: 69.5, 378.4, all) == 0 && Labels.tag(at: 69.5 + 40, 378.4 + 87 - 40, all) == 14,
            "the pointer is on an item when it is on its field")
        check(
            Labels.tag(at: 69.5, 378.4 - 60, all) == nil && Labels.tag(at: 900, 94 + 35, bag) == nil,
            "and otherwise not")
    }

    static func nameWindows(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        // the pointer is never there
        let o = NameOverlay(c, unseen: true)
        let windows = [o.names, o.summary, o.word]
        let far = NSRect(x: 90000, y: 0, width: 2560, height: 1440)
        func there() -> [Bool] { windows.map(\.isThere) }
        func layers() -> [CALayer] { o.names.contentView?.layer?.sublayers ?? [] }
        check(
            windows.allSatisfy {
                !$0.canBecomeKey && !$0.canBecomeMain && $0.ignoresMouseEvents
                    && $0.styleMask.contains(.nonactivatingPanel)
            }, "nobody can click on the windows or type into them")
        check(there() == [false, false, false], "without names there is no window")
        o.show(list(c), over: far, above: 26)
        check(
            there() == [true, false, false] && o.names.frame == NSRect(x: 90000, y: 148, width: 2560, height: 690),
            "the names' window is just over the list: \(o.names.frame)")
        check(o.names.level.rawValue == 27, "and one step above the game")
        let old = layers()
        let places = old.map(\.position)
        o.show(list(c, up: 3.25), over: far, above: 26)
        check(
            old.count == 56 && old.elementsEqual(layers(), by: ===)
                && layers().map(\.position) == places.map { NSPoint(x: $0.x, y: $0.y + 6.5) },
            "when the list scrolls, the same labels only move")
        o.show(list(c), over: far, above: 200)
        check(o.names.level.rawValue == 100, "menus stay above them")
        layers()[0].position.x += 1
        let place = layers()[0].position
        var same = list(c)
        same.number = 7
        o.show(same, over: far, above: 200)
        check(layers()[0].position == place, "when another picture shows the same, nothing is done")
        o.search = "deng"
        check(o.hits == 3 && there() == [true, true, false], "while you search there is one more: \(o.hits) found")
        o.search = ""
        check(o.hits == 0 && there() == [true, false, false], "and it goes away with the search")

        // The pointer, wherever it is now: the game lies so that it is on the sixth item.
        o.onlyPointed = true
        check(there() == [false, false, false], "only the item under the pointer, and there is none: no window")
        o.hide()
        let at = NSEvent.mouseLocation
        let near = NSRect(x: at.x - (69.5 + 87 * 5) * 2, y: at.y - (720 - 378.4) * 2, width: 2560, height: 1440)
        o.show(list(c), over: near, above: 26)
        check(there() == [true, false, false] && layers().count == 1, "with the pointer on an item there is one name")
        o.onlyPointed = false
        check(layers().count == 56, "or all")
        o.say("暂停显示", over: near, above: 26)
        o.hide()
        check(there() == [false, false, true] && layers().isEmpty, "a word stays when the names go away")
        o.clear()
        check(there() == [false, false, false], "but not when you go on to another app")
        check(!NSApp.windows.contains { $0.isVisible && $0 is Glass }, "nothing of this was on a display")
    }

    static func nameSearchField(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        // the pointer is over the game
        let field = SearchField(unseen: true)
        let at = NSEvent.mouseLocation
        let here = NSRect(x: at.x - 1280, y: at.y - 720, width: 2560, height: 1440)
        let nowhere = NSRange(location: NSNotFound, length: 0)
        var told: [String] = []
        var ends: [Bool] = []
        field.changed = { told.append($0) }
        field.ended = { ends.append($0) }
        field.open("", over: here, above: 26)
        guard let window = NSApp.windows.last(where: { $0.level.rawValue == 27 && $0 is PanelWindow }),
            let editor = window.firstResponder as? NSTextView
        else {
            return check(false, "you can type at once")
        }
        check(
            field.isOpen && !window.isVisible && here.contains(window.frame) && abs(window.frame.midX - here.midX) < 1,
            "the field is in the upper part of the picture: \(window.frame)")
        editor.insertText("灯", replacementRange: nowhere)
        editor.insertText("灯", replacementRange: nowhere)
        check(told == ["灯", "灯灯"], "every change is told: \(told)")
        editor.selectAll(nil)
        editor.setMarkedText("xiang ri", selectedRange: NSRange(location: 8, length: 0), replacementRange: nowhere)
        check(told.last == "xiang ri", "also what an input method has not finished: \(told)")
        editor.insertText("向日葵", replacementRange: nowhere)
        check(told.last == "向日葵" && editor.string == "向日葵", "and what it makes of it: \(told)")
        told = []
        field.open("", over: here, above: 26)
        check(
            told.isEmpty && editor.selectedRange() == NSRange(location: 0, length: 3),
            "Control-F once more selects the text")
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        check(field.isOpen && window.firstResponder === editor, "Tab does nothing")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        check(!field.isOpen && ends == [true] && told.isEmpty, "Enter closes it and keeps what was found")
        field.open("灯", over: here, above: 26)
        check(editor.string == "灯" && told.isEmpty, "it opens with the last text")
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        check(!field.isOpen && ends == [true, false], "Esc clears it")
        field.open("灯", over: here, above: 26)
        window.resignKey()
        check(!field.isOpen && ends == [true, false, true], "a click into the game keeps it")
        field.open("灯", over: here.offsetBy(dx: 5000, dy: 0), above: 26)
        window.resignKey()
        check(!field.isOpen && ends == [true, false, true, false], "one somewhere else clears it")
        field.open("灯", over: here, above: 26)
        field.close()
        check(!field.isOpen && ends.count == 4 && told.isEmpty, "and the program can close it without a word")
    }
}
