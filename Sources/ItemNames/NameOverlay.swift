import AppKit

/// Shows the names over the game, in a window that lets every click and key through. On no display at all while there
/// is nothing to show. Main thread only. After the class Overlay in PetitLabels' Labels.cs
/// (https://github.com/SproutNan/PetitLabels, AGPL-3.0-only).
final class NameOverlay {
    /// All names, or only that of the item under the pointer.
    var onlyPointed = false { didSet { if onlyPointed != oldValue { draw() } } }
    /// What is looked for in the building list, and how many of the items on the display fit it.
    var search: String {
        get { finder.typed }
        set {
            finder.typed = newValue
            draw()
        }
    }
    private(set) var hits = 0

    let names: Glass, summary: Glass, word: Glass  // small ones at three places
    private let catalogue: Catalogue, finder: NameSearch
    private var reading = Reading(), frame = NSRect.zero, level = 0
    private var pointer = NSPoint.zero, pointed: Int?, timer: Timer?, words = 0

    /// `unseen`: for tests, nothing appears on the display.
    init(_ catalogue: Catalogue, unseen: Bool = false) {
        self.catalogue = catalogue
        finder = NameSearch(catalogue)
        names = Glass(unseen: unseen)
        summary = Glass(unseen: unseen)
        word = Glass(unseen: unseen)
    }

    /// `frame`: where the game's picture is on the display, in macOS' coordinates (points, from the lower left corner).
    /// `level`: the layer of the game's window.
    func show(_ reading: Reading, over frame: NSRect, above level: Int) {
        var last = self.reading
        last.number = reading.number
        // most of the time nothing moves
        guard reading != last || frame != self.frame || level != self.level else { return }
        (self.reading, self.frame, self.level) = (reading, frame, level)
        watch(!reading.tags.isEmpty)
        draw()
    }

    func hide() { show(Reading(), over: frame, above: level) }

    /// Everything away at once.
    func clear() {
        hide()
        word.hide()
    }

    /// A short word in the upper part of the picture, for example that the names pause now.
    func say(_ text: String, for seconds: Double = 1.5, over frame: NSRect, above level: Int) {
        word.show(
            Labels.word(text, width: frame.width / frame.height * 720, catalogue.language), over: frame, above: level)
        words += 1
        let mine = words
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            if self?.words == mine { self?.word.hide() }
        }
    }

    private func draw() {
        pointed = under(pointer)
        let searching = finder.isOn(reading)
        let sheet = Labels.names(
            reading, pointed: pointed, onlyPointed: onlyPointed, fits: searching ? finder.fits : nil, catalogue)
        hits = sheet.hits
        names.show(sheet, over: frame, above: level)
        if searching {
            summary.show(
                Labels.summary(finder.typed, hits: hits, reading, catalogue.language), over: frame, above: level)
        } else {
            summary.hide()
        }
    }

    /// Looks where the pointer is, but only while a list is open. Nothing has to be done until it comes to another
    /// item.
    private func watch(_ on: Bool) {
        guard on != (timer != nil) else { return }
        timer?.invalidate()
        timer = nil
        guard on else { return }
        pointer = NSEvent.mouseLocation
        let t = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in self?.follow() }
        t.tolerance = 0.01
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func follow() {
        let place = NSEvent.mouseLocation
        guard place != pointer else { return }
        pointer = place
        if under(place) != pointed { draw() }
    }

    private func under(_ p: NSPoint) -> Int? {
        let unit = frame.height / 720
        guard unit > 0 else { return nil }
        return Labels.tag(at: (p.x - frame.minX) / unit, (frame.maxY - p.y) / unit, reading)
    }
}

/// A window for labels. Nobody can click on it or type into it. It is there only while it has something to show,
/// because as long as any window lies over the game, macOS has to put every picture of the game together with it.
final class Glass: NSPanel {
    private let board = LabelBoard(), unseen: Bool
    private(set) var isThere = false
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // the game's picture also covers the menu bar
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }

    init(unseen: Bool) {
        self.unseen = unseen
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        canHide = false
        isRestorable = false
        isExcludedFromWindowsMenu = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSView()
        view.layer = board.layer
        view.wantsLayer = true  // in this order the layer stays ours
        contentView = view
    }

    /// Right above the game's window, which is at `level`, but always below menus.
    func show(_ sheet: Labels.Sheet, over game: NSRect, above level: Int) {
        guard !sheet.pieces.isEmpty, game.width > 0, game.height > 0 else { return hide() }
        let place = sheet.place(over: game)
        let above = NSWindow.Level(min(level + 1, NSWindow.Level.popUpMenu.rawValue - 1))
        // away first, or for a moment the old names are at the new place
        if place != frame {
            hide()
            setFrame(place, display: false)
        }
        if above != self.level { self.level = above }
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: game.midX, y: game.midY)) }
        board.show(sheet, over: game, pixels: Double(screen?.backingScaleFactor ?? 2))
        if !isThere {
            isThere = true
            if !unseen { orderFrontRegardless() }
        }
    }

    func hide() {
        guard isThere else { return }
        isThere = false
        orderOut(nil)
        board.clear()
    }
}
