import CoreVideo
import Foundation
import Vision
import os

/// Glen's question whether you want to buy something. Used from one thread; its text is read on another one.
/// After PetitLabels (shop_areas and Collection.shop in collection_view.py, AGPL-3.0).
final class Shop {
    /// Where the item's name is written, and what that and the speaker's name look like: to know the question again.
    private struct Question {
        let name: Area, look: [UInt8]
        func isSame(as other: Question) -> Bool {
            name == other.name && zip(look, other.look).allSatisfy { abs(Int($0) - Int($1)) <= 12 }
        }
    }

    private let catalogue: Catalogue, amounts: Amounts, text: (CVPixelBuffer) -> String
    private let pause: TimeInterval
    private let queue = DispatchQueue(label: "item names: shop", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private var isReady = false, last: Question?  // the question in the last picture
    // the one whose text was read, and the item: empty until we know it
    private var known: (question: Question, item: OSAllocatedUnfairLock<String>)?

    /// `text` reads a line of text; tests have one of their own. `pause`: until it is asked again after nothing.
    init(
        _ catalogue: Catalogue, _ amounts: Amounts, pause: TimeInterval = 2, text: ((CVPixelBuffer) -> String)? = nil
    ) {
        self.pause = pause
        self.catalogue = catalogue
        self.amounts = amounts
        let language = catalogue.language
        self.text = text ?? { Shop.text($0, language) }
    }

    /// Where the question would be, with scale 1; and once it is there and not read yet, its two names with a higher
    /// scale. At most three areas.
    func wants(width: Int) -> [Area] {
        guard amounts.count > 0 else { return [] }  // nothing to tell
        if !isReady, let empty = Shop.buffer(200, 100) {
            // The first text takes Vision a sixth of a second, and a quarter of a minute when macOS is new. That should
            // be over before Glen asks.
            isReady = true
            queue.async(qos: .utility) { [text] in _ = text(empty) }
        }
        let all = Area(x: width / 2 - 280, y: 489, w: 513, h: 160)
        guard let last, known?.question.isSame(as: last) != true else { return [all] }
        return [all] + Shop.lines(last.name, width, scale: 4)
    }

    /// nil when it is not there. Otherwise the amount is 0 as long as the text is not read, or when we don't know the
    /// item or never saw one.
    func read(_ view: Picture, _ details: [Detail]) -> Reading.Offer? {
        // forgotten, and nobody keeps the view up to date for us any more
        guard amounts.count > 0 else {
            last = nil
            known = nil
            return nil
        }
        guard let question = Shop.question(in: view) else {
            last = nil
            return nil
        }
        var isKnown = known?.question.isSame(as: question) == true
        if !isKnown, last?.isSame(as: question) == true {  // it stands still
            let lines = Shop.lines(question.name, view.width, scale: 4).compactMap { a in
                details.first { $0.area == a }.flatMap(Shop.copy)
            }
            if lines.count == 2 {
                let item = OSAllocatedUnfairLock(initialState: "")
                known = (question, item)
                isKnown = true
                queue.async { [text, catalogue, pause] in
                    // While macOS still prepares its text recognition, it may read nothing.
                    var speaker = text(lines[0])
                    for _ in 0..<15 where speaker.isEmpty {
                        Thread.sleep(forTimeInterval: pause)
                        speaker = text(lines[0])
                    }
                    guard Catalogue.plain(speaker) == Catalogue.plain(catalogue.language.glen) else { return }
                    let said = text(lines[1])
                    if let name = catalogue.item(called: said) {
                        item.withLock { $0 = name }
                    } else {
                        Log.note("item names: Glen asks about \"\(said)\", which is no item we know")
                    }
                }
            }
        }
        last = question
        let item = isKnown ? known!.item.withLock { $0 } : ""
        return .init(
            name: item, amount: amounts[item] ?? 0, x: Float(question.name.x + question.name.w / 2),
            y: Float(question.name.y - 15))
    }

    /// The question in this picture: a yellow sign with the speaker's name, light paper, and on it a name and below it
    /// a price in blue letters.
    private static func question(in v: Picture) -> Question? {
        let c = v.width / 2
        let x = c - 264
        let y = 570
        guard c >= 280 else { return nil }
        // how many pixels of this colour, and where
        func find(_ xs: Range<Int>, _ ys: Range<Int>, _ low: SIMD4<UInt8>, _ high: SIMD4<UInt8>) -> (
            n: Int, l: Int, r: Int, t: Int, b: Int
        ) {
            var n = 0
            var l = Int.max
            var r = 0
            var t = Int.max
            var b = 0
            for y in ys {
                for x in xs {
                    let p = UnsafeRawPointer(v.at(x, y)).loadUnaligned(as: SIMD4<UInt8>.self)
                    if all(p .>= low), all(p .<= high) {
                        n += 1
                        l = min(l, x)
                        r = max(r, x)
                        t = min(t, y)
                        b = max(b, y)
                    }
                }
            }
            return (n, l, r, t, b)
        }
        func blue(_ xs: Range<Int>, _ ys: Range<Int>) -> (n: Int, l: Int, r: Int, t: Int, b: Int) {
            find(xs, ys, [159, 146, 40, 0], [214, 205, 126, 255])
        }
        guard find(c - 280..<c - 195, 489..<522, [99, 164, 199, 0], [161, 220, 248, 255]).n >= 1470,
            find(x..<x + 497, y..<y + 79, [190, 215, 216, 0], [236, 253, 255, 255]).n * 10 >= 497 * 79 * 6
        else { return nil }
        let name = blue(x..<x + 497, y..<y + 36)
        let w = name.r - name.l + 1
        let h = name.b - name.t + 1
        guard name.n > 0, w >= 24, 13...28 ~= h, name.r < x + 490, blue(x..<x + 220, y + 38..<y + 76).n >= 48 else {
            return nil
        }
        let area = Area(x: name.l - 3, y: name.t - 3, w: w + 6, h: h + 6)
        var look: [UInt8] = []
        for a in lines(area, v.width, scale: 1) {
            for y in a.y..<a.y + a.h {
                look.append(contentsOf: UnsafeBufferPointer(start: v.at(a.x, y), count: a.w * 4))
            }
        }
        return Question(name: area, look: look)
    }

    /// The two lines of text that matter: the speaker's name and the item's.
    private static func lines(_ item: Area, _ width: Int, scale: Int) -> [Area] {
        [
            Area(x: width / 2 - 263, y: 493, w: 50, h: 27, scale: scale),
            Area(x: item.x, y: item.y, w: item.w, h: item.h, scale: scale),
        ]
    }

    // MARK: text

    /// Reads a line of text with Vision, on this Mac. It never asks for anything and needs no network. Given plain
    /// pixels, it leaves the graphics chip alone, which it does not when it gets a CGImage.
    static func text(_ pixels: CVPixelBuffer, _ language: Language = .chinese) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = [language.reading]
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cvPixelBuffer: pixels).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(
            separator: language.isDense ? "" : " ")
    }

    private static func buffer(_ width: Int, _ height: Int) -> CVPixelBuffer? {
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &b)
        return b
    }

    private static func copy(_ d: Detail) -> CVPixelBuffer? {
        guard let b = buffer(d.width, d.height), CVPixelBufferLockBaseAddress(b, []) == 0 else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(b, []) }
        guard let to = CVPixelBufferGetBaseAddress(b) else { return nil }
        for y in 0..<d.height { memcpy(to + y * CVPixelBufferGetBytesPerRow(b), d.pixels + y * d.row, d.width * 4) }
        return b
    }

    /// The item whose name was read. Vision takes some characters for similar ones and loses others, and these are
    /// nearly always the same: that is what came out when it read all our names in fonts like the game's. So apart from
    /// an exact name, the one name counts that is the same without these differences.
    static func item(_ said: String, _ names: [String]) -> String? {
        if names.contains(said) { return said }
        let key = plain(said)
        let fit = names.filter { plain($0) == key }
        return !key.isEmpty && fit.count == 1 ? fit[0] : nil
    }
    static func plain(_ name: String) -> String {
        String(name.map { alike[$0] ?? $0 }.filter { $0 != "的" && $0 != "箱" })
    }
    private static let alike = Dictionary(
        uniqueKeysWithValues: ["箱簯稲葙籍铂稍柏廂", "鲀飩魨", "梯様", "餐䬸饗", "雏维雒", "洒酒", "市巿", "探採", "丛从", "壳売", "步歩", "的旳", "~～"]
            .flatMap { same in same.dropFirst().map { ($0, same.first!) } })
}
