import AppKit

/// Our own icon in the menu bar, only with the switch "Steady menu bar icon". Petit Mac changes its icon while the game
/// runs, and nothing can stop that from outside. This one looks like Petit Mac's does without a game, and never
/// changes.
final class SteadyIcon: NSObject {
    /// Only since macOS 26 can an app's icon be hidden in System Settings. Before that there would be two of them for
    /// good.
    static var isPossible: Bool { if #available(macOS 26, *) { true } else { false } }
    /// Since macOS 27 it has no window that others can see: one window holds the whole menu bar.
    static var isInOneWindow: Bool { if #available(macOS 27, *) { true } else { false } }
    // here macOS notes where you put it
    static let name = "PetitBoost", place = "NSStatusItem Preferred Position PetitBoost"

    private(set) var isShown = false
    var pressed: () -> Void = {}
    private let isReal: Bool  // not in the tests: there no icon ever appears
    private var item: NSStatusItem?

    // The tests put their own things here.
    /// Where it is, one place for each display. macOS 26 draws the icons itself, but our program has a window for each
    /// of them, at the same place after about 0.2 s. Those of an icon that has gone can stay for a while, but they are
    /// not visible. macOS 27 no longer shows these windows to others. AppKit keeps the place of only one of them right:
    /// in the menu bar of the display you are working on, about 20 ms after you have changed that. In the other menu
    /// bars there are only pictures of the icons.
    lazy var frames: () -> [NSRect] = { [weak self] in
        guard SteadyIcon.isInOneWindow else {
            return NSApp.windows.filter { $0.level == .statusBar && $0.isVisible }.map(\.frame)
        }
        return SteadyIcon.places(self?.windows.map(\.frame) ?? [], on: NSScreen.screens.map(\.frame))
    }
    /// The first of these windows that lies in the menu bar of a display. Elsewhere it is no place: the menu bar has
    /// slid away, or AppKit doesn't know it yet.
    static func places(_ windows: [NSRect], on displays: [NSRect]) -> [NSRect] {
        displays.compactMap { display in
            windows.first {
                $0.width > 4 && $0.midX > display.minX && $0.midX < display.maxX && abs($0.maxY - display.maxY) < 8
            }
        }
    }
    var kept: (read: () -> Any?, write: (Any) -> Void) = ({ nil }, { _ in })

    init(isReal: Bool) {
        self.isReal = isReal
        if isReal {
            kept = (
                { UserDefaults.standard.object(forKey: SteadyIcon.place) },
                { UserDefaults.standard.set($0, forKey: SteadyIcon.place) }
            )
        }
    }

    /// macOS puts it at the left end of the icons, next to Petit Mac's, until you put it somewhere else.
    func show(_ wanted: Bool) {
        guard wanted != isShown else { return }
        isShown = wanted
        if wanted {
            if isReal { make() }
        } else {
            let place = kept.read()  // macOS forgets it when the icon goes
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            if let place { kept.write(place) }
        }
    }

    /// Like an open menu: its icon is lit up while the panel is under it.
    func light(_ on: Bool) { item?.button?.highlight(on) }

    /// The windows AppKit has for it in our program: first the one of its button, then its copies.
    private var windows: [NSWindow] {
        guard let its = item?.button?.window else { return [] }
        return [its]
            + NSApp.windows.filter { $0 !== its && ($0.level == .statusBar || type(of: $0) == type(of: its)) }.sorted {
                $0.isVisible && !$1.isVisible
            }
    }

    /// For the log: what AppKit says about it.
    var story: String {
        windows.map {
            "\(type(of: $0)) at \(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height)), level \($0.level.rawValue), \($0.isVisible ? "" : "not ")visible"
        }.joined(separator: "; ")
    }

    private func make() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = SteadyIcon.name
        // It stays "not removable": then it can't be dragged out of the menu bar by accident, and macOS never asks us
        // to hide it.
        if let button = item.button {
            SteadyIcon.dress(button)
            button.target = self
            button.action = #selector(click)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        self.item = item
    }

    /// Exactly what Petit Mac's icon is made of.
    static func dress(_ button: NSButton) {
        let picture = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        picture?.isTemplate = true
        button.image = picture
        button.title = ""
        button.imagePosition = .imageLeading
        button.imageScaling = .scaleNone
        button.toolTip = "Petit Mac"
        button.setAccessibilityLabel("Petit Mac")
    }

    @objc private func click() { press(NSApp.currentEvent?.modifierFlags ?? []) }
    // with Command an icon is moved
    func press(_ keys: NSEvent.ModifierFlags) { if !keys.contains(.command) { pressed() } }
}
