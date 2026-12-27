import AppKit

/// The small field for the search in the building list, after the class Finder in PetitLabels' Labels.cs
/// (https://github.com/SproutNan/PetitLabels, AGPL-3.0-only). It gets the keyboard only because you pressed Control-F,
/// and gives it back with Enter or Esc. Main thread only.
///
/// The game stays the app in front, so its window keeps its size and its layer. But Wine tells the game that another
/// window has the keyboard now, as Windows does for PetitLabels' own field: the game stops its sound, and lets go of
/// the pointer if it held it. When the field goes away, macOS gives the keyboard back to the game's window.
final class SearchField: NSObject, NSTextFieldDelegate {
    var changed: (String) -> Void = { _ in }
    /// `keep`: Enter, or you went on in the game: what was found stays marked. Otherwise Esc, or you went somewhere
    /// else.
    var ended: (_ keep: Bool) -> Void = { _ in }
    private(set) var isOpen = false

    private let window: PanelWindow, unseen: Bool, language: Language
    private let field = NSTextField(), count = NSTextField(labelWithString: "")
    private var typed = "", listens = false, game = NSRect.zero

    /// `unseen`: for tests, nothing appears on the display and nothing takes the keyboard.
    init(_ language: Language = .chinese, unseen: Bool = false) {
        self.unseen = unseen
        self.language = language
        window = PanelWindow(unseen: unseen)
        super.init()
        window.appearance = NSAppearance(named: .aqua)
        window.hasShadow = false
        window.canHide = false
        window.left = { [weak self] in
            guard let self else { return }
            end(keep: game.contains(NSEvent.mouseLocation))
        }
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.isAutomaticTextCompletionEnabled = false
        field.cell?.isScrollable = true
        field.textColor = SearchField.dark
        field.delegate = self
        NotificationCenter.default.addObserver(
            self, selector: #selector(read), name: NSTextStorage.didProcessEditingNotification, object: nil)
    }

    /// Control-F while it is open selects everything in it.
    func open(_ text: String, over frame: NSRect, above level: Int) {
        guard !isOpen else { return takeKeyboard(100) }
        isOpen = true
        typed = text
        game = frame
        // the original's measures
        let s = min(max(frame.height / 850, 1), 2.5)
        let size = NSSize(width: 392 * s, height: 88 * s)
        window.contentView = content(size, s)
        window.level = NSWindow.Level(min(level + 1, NSWindow.Level.popUpMenu.rawValue - 1))
        window.setFrame(
            NSRect(
                x: (frame.midX - size.width / 2).rounded(),
                y: (frame.maxY - 0.105 * frame.height - size.height).rounded(), width: size.width, height: size.height),
            display: false)
        if !unseen { window.orderFrontRegardless() }
        takeKeyboard(100)
    }

    /// How many items on the display fit what was typed.
    func found(_ n: Int) {
        count.stringValue = typed.isEmpty ? language.say(.type) : language.say(.hits, "\(n)")
        count.sizeToFit()
    }

    /// Without a word to `ended`.
    func close() {
        guard isOpen else { return }
        isOpen = false
        listens = false
        window.orderOut(nil)
        window.makeFirstResponder(nil)
    }

    private func end(keep: Bool) {
        guard isOpen else { return }
        close()
        ended(keep)
    }

    /// Waits until you let go of Control, a second at most. The game has seen it go down. If it didn't see it come up
    /// again, it would take your next click for one with Control.
    private func takeKeyboard(_ tries: Int) {
        guard isOpen else { return }
        guard unseen || !NSEvent.modifierFlags.contains(.control) || tries == 0 else {
            return DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak self] in self?.takeKeyboard(tries - 1)
            }
        }
        if !unseen { window.makeKeyAndOrderFront(nil) }
        select()
    }

    private func select() {
        listens = false
        field.selectText(nil)
        listens = true
        guard let editor = field.currentEditor() as? NSTextView else { return }
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.inlinePredictionType = .no
    }

    // MARK: Typing

    /// Any text in our windows has changed. Not `controlTextDidChange`, which says nothing while an input method is
    /// still at work: half typed pinyin already finds things.
    @objc private func read() {
        guard isOpen, listens, let editor = field.currentEditor() else { return }
        let text = String(editor.string.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20))
        if text != typed {
            typed = text
            changed(text)
        }
    }

    /// An input method gets these keys first, so they end the search only when nothing is half typed.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline(_:)): end(keep: true)
        case #selector(NSResponder.cancelOperation(_:)): end(keep: false)
        // there is no other field
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)): break
        default: return false
        }
        return true
    }

    // MARK: Look

    private static func colour(_ r: Double, _ g: Double, _ b: Double) -> NSColor {
        NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1)
    }
    private static let dark = colour(39, 49, 47), paper = colour(250, 249, 237), cream = colour(255, 244, 211),
        gold = colour(255, 222, 97)

    private final class Box: NSView { override var isFlipped: Bool { true } }

    private func content(_ size: NSSize, _ s: Double) -> NSView {
        func font(_ size: Double) -> NSFont {
            NSFont(name: "PingFangSC-Regular", size: size * s) ?? .systemFont(ofSize: size * s)
        }
        func box(_ place: NSRect, _ colour: NSColor, _ corner: Double) -> Box {
            let b = Box(frame: place)
            b.wantsLayer = true
            b.layer?.backgroundColor = colour.cgColor
            b.layer?.cornerRadius = corner * s
            return b
        }
        let all = box(NSRect(origin: .zero, size: size), SearchField.dark, 10)
        func put(_ label: NSTextField, x: Double, middle: Double, _ colour: NSColor, widest: Double) {
            label.font = font(13)
            label.textColor = colour
            label.sizeToFit()
            if label.frame.width > widest * s {  // a longer word in another language
                label.font = font(13 * widest * s / label.frame.width)
                label.sizeToFit()
            }
            label.setFrameOrigin(NSPoint(x: x * s, y: (middle * s - label.frame.height / 2).rounded()))
            all.addSubview(label)
        }
        put(NSTextField(labelWithString: language.say(.find)), x: 14, middle: 27, SearchField.cream, widest: 66)
        put(NSTextField(labelWithString: language.say(.keys)), x: 14, middle: 64, SearchField.cream, widest: 366)
        count.stringValue = typed.isEmpty ? language.say(.type) : ""
        put(count, x: 301, middle: 27, SearchField.gold, widest: 86)
        let paper = box(NSRect(x: 83 * s, y: 13 * s, width: 206 * s, height: 28 * s), SearchField.paper, 5)
        field.font = font(16)
        field.stringValue = typed
        field.sizeToFit()
        field.frame = NSRect(
            x: 5 * s, y: ((paper.frame.height - field.frame.height) / 2).rounded(), width: paper.frame.width - 10 * s,
            height: field.frame.height)
        paper.addSubview(field)
        all.addSubview(paper)
        return all
    }
}
