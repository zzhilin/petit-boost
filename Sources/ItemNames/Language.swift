import CoreText
import Foundation

/// The languages of the game's texts, with the codes it saves. The names of the items come from names.bin, what is
/// written here are our own words over the game.
enum Language: String, CaseIterable {
    case english = "en"
    case chinese = "zh-cn"
    case traditional = "zh-tw"
    case japanese = "ja"
    case korean = "ko"
    case spanish = "es"
    case french = "fr"
    case russian = "ru"
    case thai = "th"
    case vietnamese = "vi"
    case german = "de"
    case indonesian = "id"
    case portuguese = "pt"
    case turkish = "tr"
    case italian = "it"

    /// "zh-cn", "en-us", "JA"...
    init?(code: String) {
        let c = code.lowercased().replacingOccurrences(of: "_", with: "-")
        if c.hasPrefix("zh") {
            // "zh-hans-hk" is a Mac in Hong Kong with simplified Chinese
            let isTraditional = !c.contains("hans") && ["tw", "hk", "mo", "hant", "cht"].contains { c.contains($0) }
            self = isTraditional ? .traditional : .chinese
        } else if let known = Language(rawValue: String(c.prefix { $0 != "-" })) {
            self = known
        } else {
            return nil
        }
    }

    /// As it calls itself, for the panel.
    var name: String {
        switch self {
        case .english: return "English"
        case .chinese: return "简体中文"
        case .traditional: return "繁體中文"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        case .spanish: return "Español"
        case .french: return "Français"
        case .russian: return "Русский"
        case .thai: return "ไทย"
        case .vietnamese: return "Tiếng Việt"
        case .german: return "Deutsch"
        case .indonesian: return "Bahasa Indonesia"
        case .portuguese: return "Português"
        case .turkish: return "Türkçe"
        case .italian: return "Italiano"
        }
    }

    /// Words of these languages have no spaces, or are short enough to stay in one line.
    var isDense: Bool { [.chinese, .traditional, .japanese].contains(self) }

    /// What Vision calls it.
    var reading: String {
        switch self {
        case .english: return "en-US"
        case .chinese: return "zh-Hans"
        case .traditional: return "zh-Hant"
        case .japanese: return "ja-JP"
        case .korean: return "ko-KR"
        case .spanish: return "es-ES"
        case .french: return "fr-FR"
        case .russian: return "ru-RU"
        case .thai: return "th-TH"
        case .vietnamese: return "vi-VT"
        case .german: return "de-DE"
        case .indonesian: return "id-ID"
        case .portuguese: return "pt-BR"
        case .turkish: return "tr-TR"
        case .italian: return "it-IT"
        }
    }

    /// The font of the labels. CTFont takes another one by itself for letters that a font doesn't have.
    func font(_ size: Double) -> CTFont {
        switch self {
        case .chinese: return CTFontCreateWithName("PingFangSC-Semibold" as CFString, size, nil)
        case .traditional: return CTFontCreateWithName("PingFangTC-Semibold" as CFString, size, nil)
        case .japanese: return CTFontCreateWithName("HiraginoSans-W6" as CFString, size, nil)
        case .korean: return CTFontCreateWithName("AppleSDGothicNeo-SemiBold" as CFString, size, nil)
        default: return CTFontCreateUIFontForLanguage(.emphasizedSystem, size, rawValue as CFString)!
        }
    }

    /// The neighbour who sells and offers things, as the game writes him.
    var glen: String {
        switch self {
        case .chinese: return "格连"
        case .traditional: return "格連"
        case .japanese: return "グレン"
        case .korean: return "글렌"
        case .russian: return "Гленн"
        case .thai: return "เกล็น"
        default: return "Glenn"
        }
    }

    // MARK: the game's setting

    /// The language of the game's texts, which it notes in Wine's registry. Wine writes that file now and then and at
    /// the end, so a change in the game counts from its next start on at the latest. nil when nothing is noted.
    static func game(_ places: Places) -> Language? {
        Folder(places.windowsFolder)?.contents(SavedDisplay.file).flatMap(find)
    }
    /// When the game has not noted one: that of this Mac.
    static var mac: Language { Locale.preferredLanguages.lazy.compactMap { Language(code: $0) }.first ?? .english }
    /// "MIHOYOSDK_CURRENT_LANGUAGE_h2559149783"=hex:7a,68,2d,63,6e,00
    static func find(in registry: Data) -> Language? {
        guard let at = registry.range(of: Data("\"MIHOYOSDK_CURRENT_LANGUAGE_h".utf8)) else { return nil }
        let line = String(
            decoding: registry[at.lowerBound...].prefix(160).prefix { $0 != 10 && $0 != 13 }, as: UTF8.self)
        guard let hex = line.components(separatedBy: "=hex:").dropFirst().first else { return nil }
        let bytes = hex.split(separator: ",").compactMap { UInt8($0, radix: 16) }.prefix { $0 != 0 }
        return Language(code: String(decoding: bytes, as: UTF8.self))
    }

    // MARK: our words over the game

    enum Word: Int, CaseIterable {
        case again = 0
        case asking, choose, stopped, isOn, other, nothing, failed, paused, resumed, onlyPointed, all, owned, find,
            keys,
            type, hits
    }
    /// `with` takes the place of the %.
    func say(_ word: Word, _ with: String = "") -> String {
        Language.words[self]![word.rawValue].replacingOccurrences(of: "%", with: with)
    }

    /// In the order of `Word`. The lines over the game have room for about 90 narrow letters.
    static let words: [Language: [String]] = [
        .english: [
            "Press ⌃⌥N and choose the game's window again to bring the names back",
            "macOS may be asking for permission: press ⌘Tab and click Allow",
            "Press ⌃⌥N and choose the game's window to see the item names",
            "Petit Boost no longer looks at the game's window. ⌃⌥N brings the names back",
            "Item names are on",
            "That was a window of “%”. Press ⌃⌥N and choose the game's window",
            "No window chosen. Press ⌃⌥N to choose again",
            "macOS could not open its window chooser. Press ⌃⌥N to try again",
            "Names paused", "Names are back", "Only the name under the pointer", "All names",
            "You have: %", "Find", "Only what is on screen     Enter  keep     Esc  clear", "Type a name", "% found",
        ],
        .chinese: [
            "按 ⌃⌥N 重新选择游戏窗口，继续显示名称",
            "macOS 可能正在询问权限：请按 ⌘Tab 离开游戏，点“允许”",
            "按 ⌃⌥N 选择游戏窗口，显示物品名称",
            "已停止查看游戏窗口，按 ⌃⌥N 继续显示名称",
            "物品名称已开启",
            "所选的是“%”的窗口，按 ⌃⌥N 重新选择游戏窗口",
            "未选择窗口，按 ⌃⌥N 可再次选择",
            "无法打开系统的窗口选择器，按 ⌃⌥N 重试",
            "已暂停显示名称", "已恢复显示名称", "只显示鼠标所指物品的名称", "显示全部名称",
            "【已拥有：%】", "查找物品", "仅搜当前画面    Enter  保留高亮    Esc  清除并关闭", "输入名称", "% 个匹配",
        ],
        .traditional: [
            "按 ⌃⌥N 重新選擇遊戲視窗，繼續顯示名稱",
            "macOS 可能正在詢問權限：請按 ⌘Tab 離開遊戲，點「允許」",
            "按 ⌃⌥N 選擇遊戲視窗，顯示物品名稱",
            "已停止查看遊戲視窗，按 ⌃⌥N 繼續顯示名稱",
            "物品名稱已開啟",
            "所選的是「%」的視窗，按 ⌃⌥N 重新選擇遊戲視窗",
            "未選擇視窗，按 ⌃⌥N 可再次選擇",
            "無法打開系統的視窗選擇器，按 ⌃⌥N 重試",
            "已暫停顯示名稱", "已恢復顯示名稱", "只顯示指標下方物品的名稱", "顯示全部名稱",
            "【已擁有：%】", "尋找物品", "僅搜尋目前畫面    Enter  保留標示    Esc  清除並關閉", "輸入名稱", "% 個符合",
        ],
        .japanese: [
            "⌃⌥N を押してゲームのウインドウを選び直すと、名前がまた表示されます",
            "macOS が許可を求めているようです。⌘Tab を押して「許可」をクリックしてください",
            "⌃⌥N を押してゲームのウインドウを選ぶと、アイテム名が表示されます",
            "ゲームのウインドウの読み取りを停止しました。⌃⌥N で再開します",
            "アイテム名の表示：オン",
            "選ばれたのは「%」のウインドウです。⌃⌥N でゲームのウインドウを選んでください",
            "ウインドウが選ばれていません。⌃⌥N でもう一度選べます",
            "macOS のウインドウ選択画面を開けませんでした。⌃⌥N でもう一度試せます",
            "名前の表示を一時停止", "名前の表示を再開", "ポインタの下の名前だけ表示", "すべての名前を表示",
            "【所持数：%】", "検索", "画面内のみ検索    Enter  結果を残す    Esc  消して閉じる", "名前を入力", "% 件",
        ],
        .korean: [
            "⌃⌥N을 눌러 게임 윈도우를 다시 선택하면 이름이 다시 표시됩니다",
            "macOS가 권한을 요청하고 있을 수 있습니다. ⌘Tab을 누르고 ‘허용’을 클릭하세요",
            "⌃⌥N을 눌러 게임 윈도우를 선택하면 아이템 이름이 표시됩니다",
            "게임 윈도우 보기를 중지했습니다. ⌃⌥N을 누르면 이름이 다시 표시됩니다",
            "아이템 이름 표시 켜짐",
            "‘%’의 윈도우를 선택했습니다. ⌃⌥N을 눌러 게임 윈도우를 선택하세요",
            "선택한 윈도우가 없습니다. ⌃⌥N을 눌러 다시 선택하세요",
            "macOS의 윈도우 선택기를 열 수 없습니다. ⌃⌥N을 눌러 다시 시도하세요",
            "이름 표시 일시 정지", "이름 표시 다시 시작", "포인터가 가리키는 이름만 표시", "모든 이름 표시",
            "보유: %", "검색", "현재 화면만 검색    Enter  결과 유지    Esc  지우고 닫기", "이름 입력", "%개",
        ],
        .spanish: [
            "Pulsa ⌃⌥N y vuelve a elegir la ventana del juego para ver los nombres",
            "Puede que macOS esté pidiendo permiso: pulsa ⌘Tab y haz clic en Permitir",
            "Pulsa ⌃⌥N y elige la ventana del juego para ver los nombres de los objetos",
            "Petit Boost ya no mira la ventana del juego. ⌃⌥N recupera los nombres",
            "Los nombres de los objetos están activados",
            "Era una ventana de «%». Pulsa ⌃⌥N y elige la ventana del juego",
            "No has elegido ninguna ventana. Pulsa ⌃⌥N para elegir de nuevo",
            "macOS no pudo abrir su selector de ventanas. Pulsa ⌃⌥N para reintentar",
            "Nombres en pausa", "Los nombres han vuelto", "Solo el nombre bajo el puntero", "Todos los nombres",
            "Tienes: %", "Buscar", "Solo lo que hay en pantalla     Enter  conservar     Esc  borrar",
            "Un nombre", "%",
        ],
        .french: [
            "Appuyez sur ⌃⌥N et choisissez à nouveau la fenêtre du jeu pour revoir les noms",
            "macOS demande peut-être une autorisation : ⌘Tab, puis cliquez sur Autoriser",
            "Appuyez sur ⌃⌥N et choisissez la fenêtre du jeu pour voir les noms des objets",
            "Petit Boost ne regarde plus la fenêtre du jeu. ⌃⌥N réaffiche les noms",
            "Les noms des objets sont activés",
            "C’était une fenêtre de « % ». ⌃⌥N, puis choisissez la fenêtre du jeu",
            "Aucune fenêtre choisie. Appuyez sur ⌃⌥N pour choisir à nouveau",
            "macOS n’a pas pu ouvrir son sélecteur de fenêtres. ⌃⌥N pour réessayer",
            "Noms en pause", "Les noms sont de retour", "Seulement le nom sous le pointeur", "Tous les noms",
            "Possédés : %", "Chercher", "Seulement à l’écran     Entrée  garder     Esc  effacer", "Un nom", "%",
        ],
        .russian: [
            "Нажмите ⌃⌥N и снова выберите окно игры, чтобы вернуть названия",
            "Возможно, macOS ждёт разрешения: нажмите ⌘Tab и выберите «Разрешить»",
            "Нажмите ⌃⌥N и выберите окно игры, чтобы видеть названия предметов",
            "Petit Boost больше не смотрит на окно игры. ⌃⌥N вернёт названия",
            "Названия предметов включены",
            "Это было окно «%». Нажмите ⌃⌥N и выберите окно игры",
            "Окно не выбрано. Нажмите ⌃⌥N, чтобы выбрать снова",
            "macOS не удалось открыть выбор окна. Нажмите ⌃⌥N, чтобы повторить",
            "Названия скрыты", "Названия снова видны", "Только название под указателем", "Все названия",
            "У вас есть: %", "Поиск", "Только на экране     Enter  оставить     Esc  очистить", "Название", "%",
        ],
        .thai: [
            "กด ⌃⌥N แล้วเลือกหน้าต่างเกมอีกครั้งเพื่อแสดงชื่อต่อ",
            "macOS อาจกำลังขอสิทธิ์: กด ⌘Tab แล้วคลิก “อนุญาต”",
            "กด ⌃⌥N แล้วเลือกหน้าต่างเกมเพื่อแสดงชื่อไอเทม",
            "หยุดดูหน้าต่างเกมแล้ว กด ⌃⌥N เพื่อแสดงชื่ออีกครั้ง",
            "เปิดการแสดงชื่อไอเทมแล้ว",
            "นั่นคือหน้าต่างของ “%” กด ⌃⌥N แล้วเลือกหน้าต่างเกม",
            "ยังไม่ได้เลือกหน้าต่าง กด ⌃⌥N เพื่อเลือกอีกครั้ง",
            "macOS เปิดตัวเลือกหน้าต่างไม่ได้ กด ⌃⌥N เพื่อลองอีกครั้ง",
            "หยุดแสดงชื่อชั่วคราว", "แสดงชื่อต่อแล้ว", "เฉพาะชื่อที่อยู่ใต้ตัวชี้", "แสดงชื่อทั้งหมด",
            "มีอยู่: %", "ค้นหา", "เฉพาะบนหน้าจอ     Enter  คงไว้     Esc  ล้าง", "พิมพ์ชื่อ", "พบ %",
        ],
        .vietnamese: [
            "Nhấn ⌃⌥N và chọn lại cửa sổ trò chơi để hiện lại tên",
            "Có thể macOS đang yêu cầu cấp quyền: nhấn ⌘Tab rồi bấm Cho phép",
            "Nhấn ⌃⌥N và chọn cửa sổ trò chơi để xem tên vật phẩm",
            "Petit Boost đã ngừng xem cửa sổ trò chơi. ⌃⌥N để hiện lại tên",
            "Đã bật tên vật phẩm",
            "Đó là cửa sổ của “%”. Nhấn ⌃⌥N và chọn cửa sổ trò chơi",
            "Chưa chọn cửa sổ nào. Nhấn ⌃⌥N để chọn lại",
            "macOS không mở được trình chọn cửa sổ. Nhấn ⌃⌥N để thử lại",
            "Đã tạm ẩn tên", "Đã hiện lại tên", "Chỉ hiện tên dưới con trỏ", "Hiện tất cả tên",
            "Đang có: %", "Tìm", "Chỉ trên màn hình     Enter  giữ lại     Esc  xóa", "Nhập tên", "Tìm thấy %",
        ],
        .german: [
            "⌃⌥N drücken und das Spielfenster neu wählen, um die Namen wieder zu sehen",
            "macOS fragt vielleicht nach einer Erlaubnis: ⌘Tab drücken und auf „Erlauben“ klicken",
            "⌃⌥N drücken und das Spielfenster wählen, um die Namen der Gegenstände zu sehen",
            "Petit Boost sieht das Spielfenster nicht mehr an. ⌃⌥N bringt die Namen zurück",
            "Namen der Gegenstände sind an",
            "Das war ein Fenster von „%“. ⌃⌥N drücken und das Spielfenster wählen",
            "Kein Fenster gewählt. Mit ⌃⌥N noch einmal wählen",
            "macOS konnte die Fensterauswahl nicht öffnen. Mit ⌃⌥N noch einmal versuchen",
            "Namen pausiert", "Namen sind wieder da", "Nur der Name unter dem Zeiger", "Alle Namen",
            "Im Besitz: %", "Suche", "Nur auf dem Bildschirm     Enter  behalten     Esc  löschen", "Name", "%",
        ],
        .indonesian: [
            "Tekan ⌃⌥N dan pilih lagi jendela game untuk menampilkan nama",
            "macOS mungkin sedang meminta izin: tekan ⌘Tab lalu klik Izinkan",
            "Tekan ⌃⌥N dan pilih jendela game untuk melihat nama item",
            "Petit Boost tidak lagi melihat jendela game. ⌃⌥N menampilkan nama lagi",
            "Nama item diaktifkan",
            "Itu jendela “%”. Tekan ⌃⌥N dan pilih jendela game",
            "Tidak ada jendela yang dipilih. Tekan ⌃⌥N untuk memilih lagi",
            "macOS tidak dapat membuka pemilih jendela. Tekan ⌃⌥N untuk mencoba lagi",
            "Nama dijeda", "Nama tampil lagi", "Hanya nama di bawah penunjuk", "Semua nama",
            "Dimiliki: %", "Cari", "Hanya yang di layar     Enter  simpan     Esc  hapus", "Ketik nama", "% hasil",
        ],
        .portuguese: [
            "Pressione ⌃⌥N e escolha de novo a janela do jogo para ver os nomes",
            "O macOS pode estar pedindo permissão: pressione ⌘Tab e clique em Permitir",
            "Pressione ⌃⌥N e escolha a janela do jogo para ver os nomes dos itens",
            "O Petit Boost parou de olhar a janela do jogo. ⌃⌥N traz os nomes de volta",
            "Os nomes dos itens estão ativados",
            "Essa era uma janela de “%”. Pressione ⌃⌥N e escolha a janela do jogo",
            "Nenhuma janela escolhida. Pressione ⌃⌥N para escolher de novo",
            "O macOS não conseguiu abrir o seletor de janelas. ⌃⌥N para tentar de novo",
            "Nomes em pausa", "Os nomes voltaram", "Só o nome sob o cursor", "Todos os nomes",
            "Você tem: %", "Buscar", "Só o que está na tela     Enter  manter     Esc  limpar", "Um nome", "%",
        ],
        .turkish: [
            "Adları yeniden görmek için ⌃⌥N tuşlarına basıp oyun penceresini tekrar seçin",
            "macOS izin istiyor olabilir: ⌘Tab tuşlarına basıp İzin Ver’i tıklayın",
            "Eşya adlarını görmek için ⌃⌥N tuşlarına basıp oyun penceresini seçin",
            "Petit Boost artık oyun penceresine bakmıyor. ⌃⌥N adları geri getirir",
            "Eşya adları açık",
            "Bu, “%” penceresiydi. ⌃⌥N tuşlarına basıp oyun penceresini seçin",
            "Pencere seçilmedi. Yeniden seçmek için ⌃⌥N tuşlarına basın",
            "macOS pencere seçiciyi açamadı. Yeniden denemek için ⌃⌥N tuşlarına basın",
            "Adlar duraklatıldı", "Adlar geri geldi", "Yalnızca imlecin altındaki ad", "Tüm adlar",
            "Sizde: %", "Ara", "Yalnızca ekrandakiler     Enter  tut     Esc  temizle", "Bir ad yazın", "%",
        ],
        .italian: [
            "Premi ⌃⌥N e scegli di nuovo la finestra del gioco per rivedere i nomi",
            "Forse macOS sta chiedendo un permesso: premi ⌘Tab e fai clic su Consenti",
            "Premi ⌃⌥N e scegli la finestra del gioco per vedere i nomi degli oggetti",
            "Petit Boost non guarda più la finestra del gioco. ⌃⌥N mostra di nuovo i nomi",
            "I nomi degli oggetti sono attivi",
            "Era una finestra di “%”. Premi ⌃⌥N e scegli la finestra del gioco",
            "Nessuna finestra scelta. Premi ⌃⌥N per scegliere di nuovo",
            "macOS non è riuscito ad aprire il selettore di finestre. ⌃⌥N per riprovare",
            "Nomi in pausa", "I nomi sono tornati", "Solo il nome sotto il puntatore", "Tutti i nomi",
            "Ne hai: %", "Cerca", "Solo ciò che è a schermo     Invio  mantieni     Esc  cancella", "Un nome", "%",
        ],
    ]
}
