import CoreVideo
import Foundation
import os

/// The numbers of the lists, what is kept of them, and Glen's shop. All pictures are made up, and Vision is never
/// started: something else says what the texts are.
extension NameTests {
    private static func fill(_ v: Picture, _ x: Range<Int>, _ y: Range<Int>, _ colour: [UInt8]) {
        for j in y { for i in x { for k in 0..<3 { v.at(i, j)[k] = colour[k] } } }
    }

    /// A card of the building list with a number, made of the catalogue's examples. `nth`: which one of each digit's.
    /// As in the game a 1 is narrow and stands further to the left.
    private static func card(_ v: Picture, _ t: Tag, _ number: Int, _ c: Catalogue, nth: Int = 0) {
        let x = Int(t.x)
        let y = Int(t.y)
        let digits = String(number).compactMap(\.wholeNumberValue)
        fill(v, x - 36..<x + 36, y - 36..<y + 36, [75, 83, 90])
        for (i, digit) in digits.enumerated() {
            let all = c.digit.indices.filter { c.digit[$0] == digit }
            let example = c.block("digits").bytes + all[nth % all.count] * 96
            let left = Int((19.5 - 10.7 * Double(digits.count - 1 - i)).rounded())
            let wide = digit == 1 ? 5 : 8
            for j in 0..<12 {
                for k in 0..<wide {
                    let g = Int(example[j * 8 + (2 * k + 1) * 4 / wide])
                    let p = v.at(x + left + k, y + 18 + j)
                    p[0] = UInt8(g * 9 / 10)
                    p[1] = UInt8(g)
                    p[2] = UInt8(min(255, g * 104 / 100))
                }
            }
        }
    }

    /// A field of the bag with something colourful in it and its number, moved by thirds of a unit. One piece has no
    /// number.
    private static func disc(_ v: Picture, _ t: Tag, _ number: Int, right: Int = 0, down: Int = 0) {
        disc(v, t, number == 1 ? "" : String(number), right: right, down: down)
    }
    private static func disc(_ v: Picture, _ t: Tag, _ number: String, right: Int = 0, down: Int = 0) {
        let x = Int(t.x)
        let y = Int(t.y)
        fill(v, x - 35..<x + 35, y - 35..<y + 35, [203, 225, 229])
        for j in -28..<28 {
            for i in -28..<28 where i * i + j * j < 784 {
                for k in 0..<3 { v.at(x + i, y + j)[k] = UInt8(60 + 50 * k + (i / 9 + j / 7 + 9) % 3 * 20) }
            }
        }
        let digits = number.compactMap(\.wholeNumberValue)
        let inks = Digits.inks()
        for (n, digit) in digits.enumerated() {
            for j in -6...7 {
                for i in -5...6 {
                    let p = v.at(x + (digits.count == 1 ? 19 : 21) - 8 * (digits.count - 1 - n) + i, y + 16 + j)
                    var ink = 0
                    var rim = 0
                    for b in -1...1 {
                        for a in -1...1 {
                            let f = 14 + 3 * i - right + a
                            let g = 18 + 3 * j - down + b
                            func has(_ f: Int, _ g: Int) -> Bool {
                                0..<28 ~= f && 0..<36 ~= g && inks[digit][g * 28 + f]
                            }
                            if has(f, g) {
                                ink += 1
                            } else if (-2...2).contains(where: { d in (-2...2).contains { has(f + $0, g + d) } }) {
                                rim += 1
                            }
                        }
                    }
                    for k in 0..<3 {
                        p[k] = UInt8(
                            (Int(p[k]) * (9 - ink - rim) + ink * [38, 66, 88][k] + rim * [203, 229, 234][k]) / 9)
                    }
                }
            }
        }
    }

    static func amountDigits(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        let d = Digits(c)
        let v = Picture(width: 200)
        let t = Tag(x: 100, y: 100, name: "")
        var right = 0
        var wrong: [String] = []
        func say(_ number: Int, _ said: Int?) {
            if said == number { right += 1 } else if let said { wrong.append("\(number) as \(said)") }
        }
        for n in 1...99 {
            for nth in 0..<4 {
                card(v, t, n, c, nth: nth)
                say(n, d.building(v, t))
            }
        }
        check(right > 380 && wrong.isEmpty, "the numbers of the building list: \(right) of 396 read, wrong \(wrong)")
        card(v, t, 365, c)
        check(d.building(v, t) == 365, "three digits")
        fill(v, 104..<112, 116..<132, [140, 160, 170])
        check(d.building(v, t) == nil, "a digit that can't be read: no number at all")
        for n in [1000, 1234, 2111, 9876] {
            card(v, t, n, c)
            check(d.building(v, t) == n, "four digits: \(n) as \(String(describing: d.building(v, t)))")
        }
        card(v, t, 234, c)
        fill(v, 93..<96, 128..<133, [170, 193, 201])
        check(d.building(v, t) == nil, "a comma beside the number")
        card(v, t, 7, c)
        fill(v, 112..<114, 119..<129, [170, 193, 201])
        check(d.building(v, t) == nil, "a 1 that is too small to count")
        fill(v, 60..<140, 60..<140, [75, 83, 90])
        check(d.building(v, t) == nil, "no number in the building list means that we don't know")
        for (x, y) in [(119..<121, 118..<130), (125..<127, 118..<130), (119..<127, 123..<125)] {
            fill(v, x, y, [140, 160, 170])
        }
        check(d.building(v, t) == nil, "an H is no digit")
        card(v, t, 14, c)
        fill(v, 100..<118, 110..<135, [77, 215, 247])
        check(d.building(v, t) == nil, "the pointer over the first digit")
        card(v, t, 14, c)
        fill(v, 90..<100, 100..<109, [77, 215, 247])
        check(d.building(v, t) == 14, "an item as yellow as the pointer")

        right = 0
        wrong = []
        for n in 1...99 {
            disc(v, t, n, right: n % 3, down: n / 3 % 3)
            say(n, d.bag(v, t))
        }
        check(right > 96 && wrong.isEmpty, "the numbers of the bag: \(right) of 99 read, wrong \(wrong)")
        disc(v, t, 808)
        check(d.bag(v, t) == 808, "three digits in the bag")
        disc(v, t, 70)
        fill(v, 118..<126, 108..<126, [60, 60, 160])
        check(d.bag(v, t) == nil, "the second digit is hidden")
        disc(v, t, 70)
        fill(v, 108..<116, 108..<126, [60, 60, 160])
        check(d.bag(v, t) == nil, "the first digit is hidden")
        disc(v, t, 83)
        fill(v, 108..<136, 102..<134, [77, 215, 247])
        check(d.bag(v, t) == nil, "the pointer over a number of the bag")
        disc(v, t, 83)
        var full: [UInt8] = []
        for y in 0..<700 { full.append(contentsOf: UnsafeBufferPointer(start: v.at(0, y), count: v.row)) }
        disc(v, t, 1)
        for i in full.indices { v.pixels[i] = UInt8((Int(v.pixels[i]) * 6 + Int(full[i]) * 4) / 10) }
        check(d.bag(v, t) == nil, "a number that is still faint is not the same as none")
        disc(v, t, 83)
        fill(v, 96..<106, 97..<106, [77, 215, 247])
        check(d.bag(v, t) == 83, "an item of the bag as yellow as the pointer")
        disc(v, t, "07")
        check(d.bag(v, t) == nil, "no number begins with 0")
        disc(v, t, 1)
        check(d.bag(v, t) == 1, "one piece has no number")
        disc(v, t, 83)
        for i in 0..<v.row * v.height { v.pixels[i] = UInt8(Int(v.pixels[i]) * 7 / 10) }
        check(d.bag(v, t) == nil, "a darker bag, for example behind a question")
        let low = Tag(x: 100, y: 620, name: "")
        disc(v, low, 83)
        check(d.bag(v, low) == nil, "the lower edge, where the list fades away")
        for t in [Tag(x: 3, y: 3, name: ""), Tag(x: 199, y: 699, name: ""), Tag(x: -50, y: 900, name: "")] {
            _ = Digits.pixels(v, t)
            check(d.building(v, t) == nil && d.bag(v, t) == nil, "a field that is not in the picture")
        }
    }

    static func amountsSeen(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        let v = Picture(width: 400)
        var now = 100.0
        /// Shows a list to `a` for some pictures of the game, 60 in a second. The fields come in another order every
        /// time.
        func show(_ a: Amounts, _ screen: Screen, _ tags: [Tag], pictures: Int = 12) {
            for i in 0..<pictures {
                a.see(Reading(screen: screen, tags: (0..<tags.count).map { tags[($0 + i) % tags.count] }), v, now: now)
                now += 1.0 / 60
            }
        }
        var a = Amounts(c, file: nil)
        let two = [Tag(x: 60, y: 200, name: "a"), Tag(x: 147, y: 200, name: "b")]
        card(v, two[0], 12, c)
        card(v, two[1], 7, c)
        show(a, .compact, two, pictures: 8)
        check(a.count == 0, "read once is not enough")
        show(a, .compact, two, pictures: 4)
        check(a["a"] == 12 && a["b"] == 7, "twice the same, 0.13 s apart")
        card(v, two[0], 13, c)
        show(a, .compact, two, pictures: 6)
        check(a["a"] == 12, "a new number has to stay for a moment")
        show(a, .compact, two, pictures: 14)
        check(a["a"] == 13, "then it counts")
        fill(v, 20..<190, 160..<240, [75, 83, 90])
        show(a, .compact, two, pictures: 30)
        check(a["a"] == 13 && a["b"] == 7, "what can't be read any more keeps its amount")
        a = Amounts(c, file: nil)
        card(v, two[0], 12, c)
        card(v, two[1], 7, c)
        for i in 0..<60 {
            a.see(
                Reading(screen: .compact, tags: two.map { Tag(x: $0.x - Float(i), y: $0.y, name: $0.name) }), v,
                now: now)
            now += 1.0 / 60
        }
        check(a.count == 0, "never while the list moves")
        show(a, .compact, [two[0], Tag(x: two[1].x, y: 200, name: "a")])
        check(a.count == 0, "a name that is there twice in the building list is wrong once")

        var bag: [Tag] = []  // four in a row, each one a little lower than the one before
        for (i, (name, number)) in [("x", 5), ("a", 99), ("a", 40), ("b", 1), ("c", 8), ("c", 7), ("c", 6), ("y", 3)]
            .enumerated()
        {
            bag.append(Tag(x: Float(60 + i % 4 * 69), y: Float(200 + i / 4 * 69 + i % 4 * 2), name: name))
            disc(v, bag[i], number)
        }
        func seen(_ tags: [Tag]) -> [String: Int] {
            let a = Amounts(c, file: nil)
            show(a, .bag, tags)
            var all: [String: Int] = [:]
            for n in ["x", "a", "b", "c", "y"] { all[n] = a[n] }
            return all
        }
        func without(_ i: Int) -> [Tag] { Array(bag[..<i] + bag[(i + 1)...]) }
        check(
            seen(bag) == ["a": 139, "b": 1, "c": 21],
            "the stacks of an item are added; there may be more of the first and the last one: \(seen(bag))")
        check(seen(without(5)) == ["a": 139, "b": 1], "a field without a name between the stacks: \(seen(without(5)))")
        check(seen(without(3)) == [:], "one at the end of a row, and what is on both sides of it: \(seen(without(3)))")
        a = Amounts(c, file: nil)
        show(a, .bag, bag)
        show(a, .bag, Array(bag[2...]))
        check(a["a"] == 139, "scrolled: one of two stacks is out of sight, and the amount stays")
        disc(v, bag[3], 50)
        show(a, .bag, Array(bag[3...]))
        check(a["b"] == nil && a["c"] == 21, "more than we knew, but maybe not all: nothing is known any more")
        now += 2
        disc(v, bag[2], 2)
        show(a, .bag, bag)
        check(a["a"] == 101 && a["b"] == 50, "opened again, with other amounts")
        fill(v, Int(bag[5].x) + 8..<Int(bag[5].x) + 30, Int(bag[5].y) + 8..<Int(bag[5].y) + 26, [77, 215, 247])
        check(seen(bag) == ["a": 101, "b": 50], "one stack that can't be read: no amount for this item")
        show(a, .shop, bag)
        show(a, .none, [])
        check(a.count == 3, "nothing is read where there is no list")

        // Sorted by number, price or age: the stacks of an item are anywhere.
        func put(_ all: [(String, Int)]) {
            for (i, (name, number)) in all.enumerated() {
                bag[i].name = name
                disc(v, bag[i], number)
            }
        }
        func known(_ a: Amounts) -> Int { ["x", "a", "b", "c", "d", "e", "f", "g", "y"].filter { a[$0] != nil }.count }
        let apart = [("x", 5), ("a", 99), ("b", 1), ("a", 40), ("c", 8), ("d", 7), ("e", 6), ("y", 3)]
        let other = [("x", 5), ("a", 99), ("b", 1), ("f", 40), ("c", 8), ("d", 7), ("e", 6), ("y", 3)]
        a = Amounts(c, file: nil)
        put(other)
        show(a, .bag, bag)
        check(known(a) == 6, "another bag: \(known(a))")
        put(apart)
        show(a, .bag, bag)
        check(
            known(a) == 0, "an item with other items between its stacks: nothing in this bag is sure, and nothing was")
        put(other)
        show(a, .bag, bag)
        show(a, .none, [], pictures: 6)
        show(a, .bag, bag)
        check(known(a) == 0, "also further on, and after the list was lost for a moment")
        show(a, .none, [], pictures: 30)
        show(a, .bag, bag)
        check(known(a) == 6, "opened again: \(known(a))")
        a = Amounts(c, file: nil)
        put([("x", 99), ("a", 80), ("b", 80), ("c", 31), ("d", 9), ("e", 2), ("f", 1), ("y", 1)])
        show(a, .bag, bag)
        check(known(a) == 0, "sorted by number")
        put([("x", 1), ("a", 1), ("b", 1), ("c", 1), ("d", 1), ("e", 2), ("f", 3), ("y", 4)])
        show(a, .none, [], pictures: 30)
        show(a, .bag, bag)
        check(known(a) == 6, "a few that happen to be sorted: \(known(a))")
    }

    static func amountsFile(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        let file = folder + "/amounts.json"
        let v = Picture(width: 200)
        let t = Tag(x: 100, y: 200, name: "床")
        var now = 100.0
        func put(_ text: String) {
            let f = open(file, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
            write(f, text, text.utf8.count)
            close(f)
        }
        func see(_ a: Amounts, _ number: Int, for seconds: Double = 0.5) {
            card(v, t, number, c)
            for _ in 0..<Int(seconds * 60) {
                a.see(Reading(screen: .expanded, tags: [t]), v, now: now)
                now += 1.0 / 60
            }
        }
        var a: Amounts? = Amounts(c, file: file)
        check(a!.count == 0 && access(file, F_OK) != 0, "nothing is known at first, and no file is made")
        func saved() -> Int? { Amounts(c, file: file)["床"] }
        see(a!, 5)
        var s = stat()
        check(
            stat(file, &s) == 0 && s.st_mode & 0o777 == 0o600 && saved() == 5,
            "the first amount is saved at once, only for this user")
        see(a!, 6)
        check(saved() == 5, "but not again within five seconds")
        see(a!, 6, for: 5)
        check(saved() == 6, "after that it is")
        see(a!, 8)
        a = nil
        check(saved() == 8, "and at the end")
        check(access(file + ".new", F_OK) != 0, "nothing else is left in the folder")

        a = Amounts(c, file: file)
        see(a!, 8)
        unlink(file)
        check(a!.count == 0 && a!["床"] == nil, "without the file everything is forgotten")
        see(a!, 8, for: 1)
        check(a!["床"] == nil, "and an open list does not bring it back")
        now += 2
        see(a!, 9, for: 0.4)
        check(a!["床"] == 9, "until it is opened again")
        a!.forget()
        check(a!.count == 0 && access(file, F_OK) != 0, "forget")
        a = nil
        check(access(file, F_OK) != 0, "what was forgotten is not saved at the end")

        for bad in [
            "", "{", "[]", "\0\0\0\0", #"{"version":1,"items":{"床":"3"}}"#, #"{"version":2,"items":{"床":3}}"#,
            #"{"version":1,"items":{"床":1e99}}"#,
        ] {
            put(bad)
            check(saved() == nil, "a damaged file: \(bad)")
        }
        put(#"{"version":1,"items":{"床":3,"餐桌":0,"餐椅":-1,"灯":10000}}"#)
        check(Amounts(c, file: file).count == 1, "only real amounts are taken from the file")
        a = Amounts(c, file: folder + "/no such folder/amounts.json")
        see(a!, 5)
        check(a!["床"] == 5, "a file that can't be written stops nothing")
        a = nil
        unlink(file)
    }

    static func shopQuestion(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        let file = folder + "/shop.json"
        try Data(#"{"version":1,"items":{"蓝色星球仪":2}}"#.utf8).write(to: URL(fileURLWithPath: file))
        defer { unlink(file) }
        let v = Picture(width: 1280)
        let amounts = Amounts(c, file: file)
        let reads = OSAllocatedUnfairLock(
            initialState: (speaker: "格连", item: "蓝色星球仪", times: 0, isMain: false, isLate: 0))
        let shop = Shop(c, amounts, pause: 0.0001) { b in
            // the first one is empty, only to get ready
            let isSpeaker = CVPixelBufferGetWidth(b) == 200
            let isEmpty = isSpeaker && CVPixelBufferGetHeight(b) == 100
            return reads.withLock { r in
                r.isMain = r.isMain || Thread.isMainThread
                if isEmpty { return "" }
                r.times += 1
                if r.isLate > 0 {
                    r.isLate -= 1
                    return ""
                }
                return isSpeaker ? r.speaker : r.item
            }
        }
        func nobody() { fill(v, 360..<873, 489..<649, [90, 120, 60]) }
        /// Glen's question: the yellow sign, the paper, the price, and the item's name `width` units wide, as a pattern
        /// that `look` changes.
        func ask(_ width: Int = 104, look: Int = 0) {
            nobody()
            fill(v, 360..<445, 489..<522, [126, 192, 223])
            fill(v, 376..<873, 530..<649, [212, 234, 236])
            fill(v, 442..<482, 618..<636, [186, 178, 83])
            for x in 0..<width where x == 0 || x == width - 1 || (x * 5 + look) % 7 < 3 {
                fill(v, 463 + x..<464 + x, 579..<598, [186, 178, 83])
            }
        }
        var most = 0
        let empty = [UInt8](repeating: 0, count: 1 << 20)
        /// One picture, as the helper sees it. The details show nothing, the stand-in does not look at them.
        func look() -> Reading.Offer? {
            let wants = shop.wants(width: 1280)
            most = max(most, wants.count)
            return empty.withUnsafeBufferPointer { p in
                shop.read(
                    v,
                    wants.filter { $0.scale > 1 }.map {
                        Detail(area: $0, row: $0.w * $0.scale * 4, pixels: p.baseAddress!)
                    })
            }
        }
        /// Pictures until both names or this offer were read, two seconds at most.
        func look(for amount: Int) -> Bool {
            for _ in 0..<1000 {
                if let o = look(), o.amount == amount, amount > 0 || reads.withLock({ $0.times }) > 0 { return true }
                usleep(2000)
            }
            return false
        }
        func says(_ speaker: String, _ item: String) {
            reads.withLock {
                $0.speaker = speaker
                $0.item = item
                $0.times = 0
            }
        }

        fill(v, 0..<1280, 0..<700, [90, 120, 60])
        check(look() == nil, "no question")
        ask()
        fill(v, 360..<445, 489..<522, [90, 120, 60])
        check(look() == nil, "paper with blue words, but nobody's name on a yellow sign")
        ask()
        fill(v, 442..<482, 618..<636, [212, 234, 236])
        check(look() == nil, "a question without a price")
        ask()
        let first = look()
        check(
            first == .init(name: "", amount: 0, x: 515, y: 561),
            "a question that was not read yet: \(String(describing: first))")
        nobody()
        check(look() == nil && shop.wants(width: 1280).count == 1, "gone before it was read")
        ask()
        check(look(for: 2) && look() == .init(name: "蓝色星球仪", amount: 2, x: 515, y: 561), "how many you have")
        for _ in 0..<5 { _ = look() }
        check(
            reads.withLock { $0.times } == 2 && most == 3 && shop.wants(width: 1280).count == 1,
            "both names are read once, and then the details are not asked for any more")
        nobody()
        check(look() == nil, "the question is gone")
        ask()
        check(look()?.amount == 2 && reads.withLock { $0.times } == 2, "the same question again is known at once")
        let others = [
            ("其他", "蓝色星球仪", "somebody else asks"), ("格连", "星球仪", "no item we know"),
            ("格连", "汽水啵啵灯", "an item we never saw"), ("", "", "Vision reads nothing"),
        ]
        for (i, (speaker, item, what)) in others.enumerated() {
            says(speaker, item)
            ask(look: i + 1)
            let isRead = look(for: 0)
            usleep(30_000)
            check(isRead && look()?.amount == 0, what)
        }
        says("格连", "蓝色星球仪")
        reads.withLock { $0.isLate = 9 }
        ask(look: 6)
        check(look(for: 2) && reads.withLock { $0.times } == 11, "Vision is only ready at the tenth time")
        says("格连", "蓝色星球仪")
        for i in 0..<24 {
            ask(i < 12 ? 60 + 3 * i : 93, look: i)
            _ = look()
        }
        usleep(30_000)
        check(reads.withLock { $0.times } == 0, "a question that still changes is not read")
        check(look(for: 2), "then it is")
        check(shop.read(Picture(width: 300), []) == nil, "a tiny picture")
        amounts.forget()
        check(look() == nil && shop.wants(width: 1280).isEmpty, "nothing is asked for when no amounts are known")
        check(!reads.withLock { $0.isMain }, "nothing is read on our own thread")
    }

    static func shopNames(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        for (said, item) in [
            ("蓝色星球仪", "蓝色星球仪"), ("缤纷朱顶红簯", "缤纷朱顶红箱"), ("缤纷百合", "缤纷百合箱"), ("带领结猫", "带领结的猫"), ("飩飩茶杯", "鲀鲀茶杯"),
            ("庭院柚木様", "庭院柚木梯"),
        ] {
            check(Shop.item(said, c.names) == item, "\(said) is \(item)")
        }
        for said in ["", "的", "箱", "星球仪", "蓝色星球", "蓝色星球仪吗", "红色星球仪", "510"] {
            check(Shop.item(said, c.names) == nil, "\(said) is no item")
        }
        check(
            Shop.item("红柜", ["红的柜", "红箱柜"]) == nil && Shop.item("红的柜", ["红的柜", "红箱柜"]) == "红的柜",
            "two names that fit: only an exact one counts")
        check(
            Set(c.names.map(Shop.plain)).count == c.names.count,
            "no two names are the same without the differences that don't count")
    }
}
