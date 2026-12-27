import CoreText
import Foundation

/// The names in the game's other languages: which one counts, what is written, and what the search finds.
extension NameTests {
    private static let long: [Language] = Language.allCases.filter { !$0.isDense }

    static func languageOfTheGame(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        for (code, language) in [
            ("en", Language.english), ("en-us", .english), ("zh-cn", .chinese), ("zh-tw", .traditional),
            ("zh_HK", .traditional), ("zh-Hans", .chinese), ("zh-Hant", .traditional), ("zh-Hans-HK", .chinese),
            ("zh-Hant-HK", .traditional), ("JA", .japanese), ("pt-br", .portuguese), ("id", .indonesian),
        ] {
            check(Language(code: code) == language, "\(code) is \(language.name)")
        }
        check(Language(code: "") == nil && Language(code: "xx-yy") == nil, "and nothing else is a language")

        let places = Places(practiceHome: folder)
        try makeFolder(places.windowsFolder)
        let file = URL(fileURLWithPath: places.windowsFolder + "/" + SavedDisplay.file)
        func game(_ text: String) throws -> Language? {
            try Data(text.utf8).write(to: file)
            return Language.game(places)
        }
        check(Language.game(places) == nil, "no file, no language")
        let head = "WINE REGISTRY Version 2\n\n[Software\\\\miHoYo\\\\PetitPlanet] 1735000000\n#time=1db\n"
        let name = "\"MIHOYOSDK_CURRENT_LANGUAGE_h2559149783\"=hex:"
        check(
            try game(head + name + "7a,68,2d,63,6e,00\n\"other\"=dword:00000001\n") == .chinese, "the game is Chinese")
        check(try game(head + name + "66,72,00\r\n") == .french, "or French, with the other kind of line ends")
        check(try game(head + "\"other\"=dword:00000001\n") == nil, "a game that has noted nothing")
        for bad in ["", "zz,zz", "00", "ff,fe,fd", "7a"] {
            check(try game(head + name + bad + "\n") == nil, "a damaged line says nothing: \(bad)")
        }
        try places.set(namesLanguage: .korean)
        check(places.namesLanguage == .korean, "your own choice")
        try places.set(namesLanguage: nil)
        check(places.namesLanguage == nil, "and back to that of the game")
        for word in Language.Word.allCases {
            for l in Language.allCases {
                let text = Language.words[l]![word.rawValue]
                let holes = text.filter { $0 == "%" }.count
                let wants = [Language.Word.other, .owned, .hits].contains(word) ? 1 : 0
                if holes != wants || text.isEmpty { check(false, "\(l.name), \(word): \"\(text)\"") }
            }
        }
        check(
            Language.allCases.allSatisfy { Language.words[$0]?.count == Language.Word.allCases.count },
            "our own words are there in all \(Language.allCases.count) languages")
    }

    static func namesInLanguages(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        defer { c.speak(.chinese) }
        check(c.languages == Language.allCases, "the file has names in all languages of the game: \(c.languages.count)")
        check(c.names.allSatisfy { c.shown($0) == $0 }, "in Chinese every item has the name it is known by")
        for l in Language.allCases where l != .chinese {
            c.speak(l)
            let shown = c.names.map(c.shown)
            let known = shown.compactMap { $0 }
            let marks = known.filter {
                $0.contains { "{}<>\t\u{a0}".contains($0) } || $0.trimmingCharacters(in: .whitespaces) != $0
            }
            check(
                known.count > c.names.count * 9 / 10 && marks.isEmpty,
                "\(l.name): \(known.count) of \(c.names.count) names, none with marks of the game's text: \(marks.prefix(3))"
            )
            check(c.shown(Catalogue.card + "竹子") == c.shown("竹子"), "\(l.name): a card has the name of its item")
        }
        c.speak(.english)
        for (name, english) in [("竹子（植物）", "Bamboo"), ("竹子", "Bamboo Log")] {
            check(c.shown(name) == english, "\(name) is \(c.shown(name) ?? "nothing")")
        }
        check(c.shown("没有这个东西") == nil, "an item nobody can translate has no name, not a Chinese one")
        let log = c.shown("竹子")!
        check(c.item(called: log) == "竹子" && c.item(called: log.uppercased() + " ") == "竹子", "\(log) is an item")
        check(c.item(called: "") == nil && c.item(called: "Bamboo Lo") == nil, "half a name is none")
        for (l, text, name) in [
            (Language.japanese, "ドット柄ソックス（グリーンxホワイト）", "ドット柄ソックス（グリーン×ホワイト）"),
            (.turkish, "PITIR pitir PALMIYE yelpaze", "Pıtır Pıtır Palmiye Yelpaze"),
            (.traditional, "超巿櫃檯", "超市櫃檯"),
        ] {
            c.speak(l)
            check(c.item(called: text).flatMap(c.shown) == name, "\(text) is read as \(name)")
        }
        c.speak(.english)
        let twice = Dictionary(grouping: c.names) { c.shown($0) }.first { $0.key != nil && $0.value.count > 1 }
        if let twice {
            check(c.item(called: twice.key!) == nil, "a name that \(twice.value.count) items have says nothing")
        }
    }

    static func searchInLanguages(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        defer { c.speak(.chinese) }
        func finds(_ l: Language, _ typed: String, _ shown: String, _ yes: Bool = true) {
            c.speak(l)
            guard let i = c.names.firstIndex(where: { c.shown($0) == shown }) else {
                return check(false, "\(l.name): there is no \(shown)")
            }
            check(
                c.fits(c.names[i], c.pinyin[i], typed) == yes,
                "\(l.name): \"\(typed)\" \(yes ? "finds" : "does not find") \(shown)")
        }
        finds(.english, "bamb", "Bamboo Log")
        finds(.english, "LOG bam", "Bamboo Log")
        finds(.english, "bamboo x", "Bamboo Log", false)
        finds(.english, "zhu", "Bamboo Log", false)
        finds(.english, " ", "Bamboo Log", false)
        finds(.vietnamese, "do", "Ghế Tròn Rừng Ô Đỏ")
        finds(.turkish, "isigi", "Işığı Kıran Pencere")
        finds(.traditional, "zhu zi", "竹子")
        for l in Language.allCases where l != .chinese {
            c.speak(l)
            // every name finds its own item, also without capital letters and accents
            let lost = c.names.indices.filter { i in
                guard let shown = c.shown(c.names[i]) else { return false }
                return ![shown, shown.lowercased(), shown.folding(options: .diacriticInsensitive, locale: nil)]
                    .allSatisfy { c.fits(c.names[i], c.pinyin[i], $0) }
            }
            check(lost.isEmpty, "\(l.name): every item is found by its name \(lost.prefix(3).map { c.names[$0] })")
        }
    }

    static func labelsInLanguages(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        defer { c.speak(.chinese) }
        for l in Language.allCases where l != .chinese {
            c.speak(l)
            let shown = c.names.compactMap(c.shown)
            var bad: [String] = []
            var cut = 0
            for (n, text) in shown.enumerated() where n % 5 == 0 {
                for kind in [Labels.Look.Kind.compact, .expanded, .bag] {
                    let look = Labels.Look(text: text, kind: kind, language: l)
                    guard let d = Labels.draw(look, scale: 1) else {
                        bad.append(text)
                        continue
                    }
                    // never wider than its place, and above it stay the numbers of the row before
                    let widest = kind == .bag ? 66.0 : 83
                    if d.width > widest + 0.01 || (kind != .compact && d.box.minY < -12) { bad.append(text) }
                    if d.width == 27 && text.count > 4 { bad.append("no letters: \(text)") }
                    if kind == .expanded, Labels.isCut(look) { cut += 1 }
                }
            }
            check(bad.isEmpty, "\(l.name): every label fits its place \(bad.prefix(3))")
            check(cut * 5 < shown.count / 7, "\(l.name): \(cut) of \(shown.count / 5) long names end with dots")
            let whole = shown.enumerated().filter { $0.offset % 5 == 0 }.map(\.element).filter {
                var look = Labels.Look(text: $0, kind: .expanded, language: l)
                look.state = .pointed
                return Labels.isCut(look)
            }
            check(whole.isEmpty, "\(l.name): under the pointer every name is whole \(whole.prefix(3))")
            for word in Language.Word.allCases where word.rawValue < Language.Word.owned.rawValue {
                let text = l.say(word, "Petit Boost")
                let line = Labels.draw(Labels.Look(text: text, kind: .line, language: l), scale: 1)
                if line == nil || line!.width > 540 { check(false, "\(l.name): too long: \(text)") }
            }
            // what was found in the small list has an arrow below its name
            var r = Reading()
            r.screen = .compact
            r.tags = c.names.enumerated().filter { $0.offset % 50 == 0 }.map { Tag(x: 640, y: 654, name: $0.element) }
            let sheet = Labels.names(r, pointed: nil, onlyPointed: false, fits: { _ in true }, c)
            let hidden = sheet.pieces.filter {
                $0.y + (Labels.draw($0.look, scale: 1)?.box.maxY ?? 99) > sheet.area.maxY + 0.01
            }
            check(hidden.isEmpty, "\(l.name): no arrow is cut off \(hidden.prefix(3).map(\.look.text))")
        }
        // One word that is only a hair too long for its bar.
        for (text, kind, l) in [
            ("กล่องใส่สบู่แบบเรียบง่าย", Labels.Look.Kind.compact, Language.thai),
            ("กล่องใส่สบู่แบบเรียบง่าย", .expanded, .thai), ("キラキラジュース", .bag, .japanese),
        ] {
            let width = Labels.draw(Labels.Look(text: text, kind: kind, language: l), scale: 1)?.width ?? 0
            check(width > 50, "\(text) has its letters: \(width)")
        }
    }

    /// A choice in the panel counts at once. The panel can belong to the background part, whose watcher does not tell of
    /// what that program itself has written.
    static func languageChosen(_ c: Catalogue, _ folder: String, _ check: Check) throws {
        final class Ear: Owner {
            var told = 0
            func putRight() {}
            func wasPutRight() {}
            func remove() {}
            func switched(_ fix: Fix) {}
            func wished() {}
            func changedLanguage() { told += 1 }
            func wasRead() {}
            func close() {}
            func end() {}
        }
        let places = Places(practiceHome: folder)
        try makeFolder(places.support)
        try places.set(.names, on: true)
        let ear = Ear()
        let panel = Model(places)
        panel.owner = ear
        panel.set(namesLanguage: .korean)
        check(
            ear.told == 1 && places.namesLanguage == .korean && panel.report.namesLanguage == .korean,
            "the background part is told about it")

        // In place of the helper: it notes that it was started, and waits.
        let program = folder + "/helper"
        let notes = folder + "/starts"
        try "#!/bin/sh\necho x >> '\(notes)'\nexec /bin/sleep 20\n".write(
            toFile: program, atomically: true, encoding: .utf8)
        chmod(program, 0o700)
        func starts(_ n: Int, within seconds: Double) -> Bool {
            let end = Date() + seconds
            func now() -> Int { FileManager.default.contents(atPath: notes)?.split(separator: 10).count ?? 0 }
            while now() < n, Date() < end { RunLoop.main.run(until: Date() + 0.02) }
            return now() == n
        }
        let keeper = NamesKeeper(places, program)
        keeper.ended = { keeper.follow(getpid()) }
        keeper.follow(getpid())
        check(starts(1, within: 5), "the helper is started")
        keeper.follow(getpid())
        check(!starts(2, within: 0.5), "and goes on as long as nothing changes")
        panel.set(namesLanguage: .thai)
        keeper.follow(getpid())
        check(starts(2, within: 5) && !starts(3, within: 0.5), "in another language a new one is started, once")
        keeper.ended = {}
        keeper.follow(nil)
    }
}
