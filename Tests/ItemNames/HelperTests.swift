import CoreVideo
import Foundation
import ScreenCaptureKit

/// How the game's window gets to the recogniser, where its picture is, and when something is shown and which keys are
/// taken. How the helper comes and goes is tried out in SelfTest.swift. macOS' chooser and its pictures of the window
/// can't be tried out here: they would appear on your display.
extension NameTests {
    /// The parts of a picture that are wanted, made smaller.
    static func nameFeed(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        func shot(_ w: Int, _ h: Int, _ colour: (Int, Int) -> UInt32) -> Feed.Shot {
            var data = Data(count: w * h * 4)
            data.withUnsafeMutableBytes { b in
                for y in 0..<h {
                    for x in 0..<w { b.storeBytes(of: colour(x, y), toByteOffset: (y * w + x) * 4, as: UInt32.self) }
                }
            }
            return Feed.Shot(data, width: w, height: h)!
        }
        func grey(_ v: Int) -> UInt32 { UInt32(v) * 0x010101 | 0xFF00_0000 }
        func read(_ feed: Feed, _ limit: Double = 0) -> (view: Picture, details: [[UInt8]], number: UInt64)? {
            var got: (Picture, [[UInt8]], UInt64)?
            _ = feed.next(within: limit) { view, details, number, _ in
                got = (
                    view,
                    details.map { d in
                        (0..<d.height).flatMap { y in (0..<d.width).map { d.pixels[y * d.row + $0 * 4] } }
                    }, number
                )
            }
            return got
        }
        func area(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ scale: Int = 1) -> Area {
            Area(x: x, y: y, w: w, h: h, scale: scale)
        }

        // Four pixels for a unit, as on a 5K display. The colour of a pixel grows to the right and down, so the average
        // tells where it was taken from.
        let feed = Feed()
        let large = shot(5120, 2880) { x, y in grey((x / 4 + y / 4 * 3 + x % 4 + y % 4) % 200) }
        func expected(_ x: Int, _ y: Int) -> Double {
            Double((0..<16).map { ((x + y * 3 + $0 % 4 + $0 / 4) % 200) }.reduce(0, +)) / 16
        }
        feed.want(
            [
                area(3, 5, 40, 20), area(1240, 690, 90, 40), area(10, 600, 3, 2, 4), area(-5, -5, 5, 5),
                area(-3, 40, 6, 6),
            ], pause: 0)
        feed.put(large)
        let first = read(feed)
        func value(_ x: Int, _ y: Int) -> Double { first.map { Double($0.view.at(x, y)[0]) } ?? -99 }
        let places = [(3, 5), (42, 24), (1240, 690), (1279, 699), (0, 40), (2, 45)]
        check(
            feed.size.map { $0 == (5120, 2880) } == true && first?.view.width == 1280, "a 5K picture is 1280 units wide"
        )
        check(
            places.allSatisfy { abs(value($0.0, $0.1) - expected($0.0, $0.1)) <= 0.5 },
            "each unit is the average of its 16 pixels, up to the edge of the picture")
        check(value(43, 5) == 0 && value(100, 100) == 0 && value(3, 25) == 0, "only what is wanted is copied")
        let detail = first?.details.first ?? []
        func pixel(_ i: Int) -> Int {
            let x = 40 + i % 12
            let y = 2400 + i / 12
            return (x / 4 + y / 4 * 3 + x % 4 + y % 4) % 200
        }
        check(
            first?.details.count == 1 && detail.count == 96
                && detail.indices.allSatisfy { Int(detail[$0]) == pixel($0) },
            "a part in more detail comes pixel by pixel")
        check(read(feed) == nil, "a picture comes once")
        feed.same()
        check(
            read(feed)?.number == 2 && read(feed) == nil, "when nothing in the window has changed, it comes once more")
        feed.put(large)
        feed.clear()
        feed.same()
        check(read(feed) == nil, "when nobody looks any more, nothing is left")

        // Shapes that do not come out even, against a slow way that is certainly right.
        for (w, h) in [(3456, 2234), (1920, 1080), (3440, 1440)] {
            let odd = Feed()
            let picture = shot(w, h) { x, y in grey((x * 7 + y * 13) % 251) }
            let units = Int((Double(w) * 720 / Double(h)).rounded())
            let sx = Double(w) / Double(units)
            let sy = Double(h) / 720
            odd.want([area(units - 60, 640, 60, 60)], pause: 0)
            odd.put(picture)
            var worst = 0.0
            if let view = read(odd)?.view {
                for y in stride(from: 640, to: 700, by: 7) {
                    for x in stride(from: units - 60, to: units, by: 7) {
                        var sum = 0.0
                        for q in Int(Double(y) * sy)...Int(Double(y + 1) * sy) {
                            for p in Int(Double(x) * sx)...Int(Double(x + 1) * sx) {
                                let part =
                                    max(0, min(Double(p + 1), Double(x + 1) * sx) - max(Double(p), Double(x) * sx))
                                    * max(0, min(Double(q + 1), Double(y + 1) * sy) - max(Double(q), Double(y) * sy))
                                sum += Double((p * 7 + q * 13) % 251) * part
                            }
                        }
                        worst = max(worst, abs(Double(view.at(x, y)[0]) - sum / sx / sy))
                    }
                }
            } else {
                worst = 999
            }
            check(
                worst <= 0.501,
                "\(w) x \(h) with \(units) units across: at most \(String(format: "%.3f", worst)) beside the exact average"
            )
        }

        // A window with a title bar, in a larger picture: only a part of it is the game.
        var part = shot(800, 500) { x, y in x >= 50 && y >= 60 && x < 690 && y < 420 ? grey(100) : grey(250) }
        part.x = 50
        part.y = 60
        part.width = 640
        part.height = 360
        let inside = Feed()
        inside.want([area(0, 0, 1280, 700)], pause: 0)
        inside.put(part)
        check(
            read(inside).map { r in
                inside.size! == (640, 360) && (0..<1280 * 700).allSatisfy { r.view.pixels[$0 * 4] == 100 }
            } == true, "only the game's part of the window counts")
        part.width = 800
        inside.put(part)
        check(read(inside) == nil, "one that does not fit into its picture is left out")

        // How often.
        let slow = Feed()
        var paces: [Double] = []
        slow.paced = { paces.append($0) }
        slow.want([area(0, 0, 9, 9)], pause: 0.1)
        slow.want([area(0, 0, 9, 9)], pause: 0)
        slow.want([area(0, 0, 9, 9)], pause: 0)
        slow.want([area(0, 0, 9, 9)], pause: 0.1)
        check(paces == [0, 0.1], "macOS is told only when the pace changes")
        var small = shot(1280, 720) { _, _ in grey(7) }
        var count = 0
        let start = Feed.now
        while Feed.now - start < 500_000_000 {
            small.taken = Feed.now
            slow.put(small)
            if read(slow, 0.004) != nil { count += 1 }
        }
        check(
            (4...7).contains(count), "at most ten pictures a second while there is no list (\(count) in half a second)")
        slow.put(small)
        slow.want([area(0, 0, 9, 9)], pause: 0.2)
        small.taken = Feed.now
        slow.put(small)
        check(read(slow, 1) != nil, "the last picture before a stop comes, only a little later")
    }

    static func namePlace(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        let game: pid_t = 500
        let displays = [
            NSRect(x: 0, y: 0, width: 2560, height: 1440), NSRect(x: 2560, y: 190, width: 1728, height: 1117),
        ]
        func one(
            _ x: Double, _ y: Double, _ w: Double, _ h: Double, layer: Int = 0, owner: pid_t = 500, alpha: Double = 1,
            number: Int = 0
        ) -> Windows.One {
            .init(
                number: number, owner: owner, layer: layer, frame: NSRect(x: x, y: y, width: w, height: h), alpha: alpha
            )
        }
        func place(_ list: Windows.One...) -> PicturePlace? {
            PicturePlace(of: game, in: Windows(list), displays: displays)
        }
        func says(
            _ p: PicturePlace?, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ level: Int = 0, title: Double = 0
        ) -> Bool { p?.frame == NSRect(x: x, y: y, width: w, height: h) && p?.level == level && p?.title == title }

        check(
            says(place(one(0, 0, 2560, 1440, layer: 26)), 0, 0, 2560, 1440, 26),
            "full screen: the whole window, in its layer")
        check(
            says(place(one(0, 0, 2560, 1440)), 0, 0, 2560, 1440),
            "also when another app is in front and the window lies among the others")
        check(
            says(place(one(2560, 190, 1728, 1117, layer: 26)), 2560, 190, 1728, 1117, 26),
            "also on the MacBook's own display")
        check(
            says(place(one(300, 200, 1600, 932)), 300, 200, 1600, 900, title: 32)
                && says(place(one(300, 200, 1600, 928)), 300, 200, 1600, 900, title: 28)
                && says(place(one(5, 5, 1440, 932)), 5, 5, 1440, 900, title: 32),
            "in a window: the part below its title bar")
        check(
            place(one(0, 0, 1600, 1200)) == nil && place(one(0, 0, 1600, 900)) == nil
                && place(one(0, 0, 1600, 870)) == nil,
            "a window with a shape that the game has no pictures for: nobody knows where the picture begins")
        check(place() == nil && place(one(0, 0, 2560, 1440, owner: 501)) == nil, "no window of the game")

        // The game is on the display on the left. In front of it are its small window for typing Chinese and one that
        // nobody can see, behind it is another app's.
        let several = Windows([
            one(-2000, 300, 300, 40, layer: 30, number: 1), one(-9000, 0, 9000, 9000, alpha: 0, number: 2),
            one(-2560, -120, 2560, 1440, layer: 26, number: 3), one(0, 0, 5000, 3000, owner: 501, number: 4),
        ])
        check(
            PicturePlace.window(of: game, in: several)?.number == 3,
            "of several windows on two displays its largest one that can be seen")

        // Is it the game's window that was chosen?
        let full = CGSize(width: 2560, height: 1440)
        check(Sight.window([3], full, of: game, in: several) == 3, "the game's window was chosen")
        check(
            Sight.window([4], full, of: game, in: several) == nil
                && Sight.window([1], CGSize(width: 300, height: 40), of: game, in: several) == nil,
            "another app's window was, or another one of the game")
        check(
            Sight.window([], full, of: game, in: several) == 3
                && Sight.window([], CGSize(width: 1728, height: 1117), of: game, in: several) == nil,
            "macOS doesn't tell which one: its size decides")
        check(Sight.window([3], full, of: 502, in: several) == nil, "without a window of the game nothing fits")
        check(
            Sight.others(of: game, in: several) == several.all.map(\.number).filter { $0 != 3 }
                && Sight.others(of: game, in: several).contains(4) && Sight.others(of: 502, in: several).isEmpty,
            "the chooser offers only the game's window")

        // While you choose, the game must stay behind another program: in front its window lies above all others, and
        // there the chooser doesn't offer it.
        func keep(_ front: pid_t?, asking: Bool = true, times: Int = 0) -> NamesHelper.Keep {
            NamesHelper.keep(asking: asking, front: front, game: game, times: times)
        }
        check(
            keep(game) == .goInFront && keep(game, times: 19) == .goInFront,
            "the game came to the front while you choose: we go in front of it")
        check(keep(501) == .wait && keep(nil) == .wait, "another program is in front: it stays there")
        check(
            keep(game, asking: false) == .end && keep(501, asking: false) == .end && keep(game, times: 20) == .end,
            "after the choice, or after twenty times, the game may be in front again")

        // With the permission the window is found again after a break, but not when you have ended it, and not for
        // ever.
        func error(_ code: Int) -> NSError { NSError(domain: SCStreamError.errorDomain, code: code) }
        check(
            Sight.loss(error(SCStreamError.Code.userStopped.rawValue)) == .stopped
                && Sight.loss(error(SCStreamError.Code.internalError.rawValue)) == .other
                && Sight.loss(NSError(domain: "x", code: SCStreamError.Code.userStopped.rawValue)) == .other,
            "you have ended it in macOS' menu, or it broke off")
        check(
            NamesHelper.goesOn(.away, misses: 0) && NamesHelper.goesOn(.other, misses: 1)
                && NamesHelper.goesOn(.other, misses: 2) && !NamesHelper.goesOn(.other, misses: 3)
                && !NamesHelper.goesOn(.stopped, misses: 0),
            "after sleep, the lock screen or a fault it is looked for again, three times at most without a picture, and never when you have ended it"
        )
    }

    static func nameState(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        func state(
            _ screen: Screen?, front: Bool = true, chosen: Bool = true, free: Bool = true, paused: Bool = false,
            typing: Bool = false, old: Bool = false
        ) -> NamesState {
            var s = NamesState()
            s.isInFront = front
            s.isChosen = chosen
            s.isFree = free
            s.isPaused = paused
            s.isSearching = typing
            if let screen {
                var r = Reading()
                r.screen = screen
                s.found = .init(reading: r, size: CGSize(width: 5120, height: 2880), isOld: old)
            }
            return s
        }
        func says(_ s: NamesState, reads: Bool, shows: Bool, _ keys: Set<Keys.Key>) -> Bool {
            s.isReading == reads && (s.shown != nil) == shows && s.keys == keys
        }

        check(
            says(state(.expanded, front: false), reads: false, shows: false, [])
                && says(state(.bag, front: false, paused: true), reads: false, shows: false, [])
                && says(state(nil, front: false, chosen: false), reads: false, shows: false, []),
            "another app is in front: nobody looks, nothing is shown, and every key does what it always did")
        check(
            says(state(nil, chosen: false), reads: false, shows: false, [.pause]),
            "no window is chosen: only the key that opens macOS' chooser")
        check(
            says(state(nil), reads: true, shows: false, [.pause, .only])
                && says(state(Screen.none), reads: true, shows: false, [.pause, .only]),
            "in the game without a list: two keys")
        check(
            says(state(nil, free: false), reads: false, shows: false, [.pause, .only])
                && says(state(Screen.none, free: false), reads: false, shows: false, [.pause, .only]),
            "the game holds the pointer: no list can be open, so nobody looks")
        check(
            [.compact, .expanded].allSatisfy {
                says(state($0), reads: true, shows: true, [.pause, .only, .search])
                    && says(state($0, free: false), reads: true, shows: true, [.pause, .only, .search])
            }, "the building list, and with it Control-F. It is read on while the pointer rests")
        check(
            [.bag, .shop].allSatisfy { says(state($0), reads: true, shows: true, [.pause, .only]) },
            "the bag and Glen's shop have no search")
        check(
            says(state(.expanded, paused: true), reads: false, shows: false, [.pause]),
            "paused: only the key that ends it")
        var again = state(.bag, chosen: false, paused: true)
        again.isChosen = true
        check(
            says(again, reads: true, shows: true, [.pause, .only]),
            "paused, and then the window is chosen again: the names are back, as the word over the game says")
        check(
            says(state(.expanded, old: true), reads: true, shows: false, [.pause, .only])
                && says(state(.expanded, free: false, old: true), reads: false, shows: false, [.pause, .only]),
            "no pictures come any more: nothing is shown")
        check(
            says(
                state(.expanded, free: false, typing: true, old: true), reads: true, shows: true,
                [.pause, .only, .search]), "but the list stays while you type what you look for")

        var pointer = FreePointer()
        var now = 100.0
        func look(_ visible: Bool, _ x: Double, after seconds: Double = 0.2) -> Bool {
            now += seconds
            return pointer.look(visible: visible, at: NSPoint(x: x, y: 50), now: now)
        }
        check(
            !look(false, 0) && !look(false, 0) && !look(false, 5) && !look(false, -5),
            "a hidden pointer that only trembles is held by the game")
        check(look(true, 0) && look(true, 0), "a visible one is free, also when it rests")
        check(
            look(false, 0) && look(false, 0, after: 2.5) && !look(false, 0, after: 0.5),
            "for three seconds after it was hidden")
        check(look(false, 40) && look(false, 60), "one that moves is free, whatever macOS says")
        check(
            !look(false, 60, after: 4) && pointer.signs == (2, 2, 12), "and both signs are counted (\(pointer.signs))")
    }
}
