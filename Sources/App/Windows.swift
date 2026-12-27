import AppKit

/// The windows on the displays from front to back, as macOS tells every program: only places and sizes, no names and no
/// pictures, so it needs no permission.
struct Windows {
    struct One: Equatable {
        var number = 0, owner: pid_t = 0, layer = 0, frame = NSRect.zero, alpha = 1.0
        // also when the pointer touches the upper edge of the display
        func has(_ p: NSPoint) -> Bool { NSMouseInRect(p, frame, false) }
    }

    static let icons = Int(CGWindowLevelForKey(.statusWindow))  // the layer of the icons in the menu bar
    static let bar = Int(CGWindowLevelForKey(.mainMenuWindow))  // and that of the menu bar itself
    let all: [One]

    init(_ all: [One]) { self.all = all }

    /// `hidden`: also those that are on no display at the moment.
    static func now(hidden: Bool = false) -> Windows {
        let top = NSScreen.screens.first?.frame.maxY ?? 0  // here macOS counts from the top, elsewhere from the bottom
        let list =
            CGWindowListCopyWindowInfo(
                hidden ? [.optionAll] : [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return Windows(
            list.compactMap { w in
                guard let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                    let r = CGRect(dictionaryRepresentation: bounds)
                else { return nil }
                return One(
                    number: w[kCGWindowNumber as String] as? Int ?? 0,
                    owner: w[kCGWindowOwnerPID as String] as? pid_t ?? 0,
                    layer: w[kCGWindowLayer as String] as? Int ?? 0,
                    frame: NSRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height),
                    alpha: w[kCGWindowAlpha as String] as? Double ?? 1)
            })
    }

    /// Since macOS 27 one window holds a whole menu bar, so nobody can tell from outside where an icon is. A program is
    /// still told where its own ones are: `own`, at most one place for each display. They are put in here as if they
    /// had windows, and the menu bar is never taken for an icon.
    func with(_ own: [NSRect], displays: [NSRect]) -> Windows {
        var left = Array(own.enumerated())
        var all: [One] = []
        for var one in self.all {
            if one.layer == Windows.icons || one.layer == Windows.bar,
                displays.contains(where: { one.frame.minX == $0.minX && one.frame.width == $0.width })
            {
                func holds(_ f: NSRect) -> Bool { one.has(NSPoint(x: f.midX, y: f.midY)) }
                all += left.filter { holds($0.element) }.map {
                    One(number: -1 - $0.offset, owner: one.owner, layer: Windows.icons, frame: $0.element)
                }
                left.removeAll { holds($0.element) }
                one.layer = Windows.bar
            }
            all.append(one)
        }
        return Windows(all)
    }

    /// Whether the menu bar itself is in front here, in a list made by `with`.
    func isBar(at p: NSPoint) -> Bool {
        all.first { $0.alpha > 0 && $0.owner != getpid() && $0.has(p) }?.layer == Windows.bar
    }

    /// Petit Mac's own small menu: a window of Petit Mac above all normal ones, and higher than an icon.
    func menu(of petitMac: Set<pid_t>) -> NSRect? {
        all.first { petitMac.contains($0.owner) && $0.layer > 0 && $0.frame.height > 60 && $0.alpha > 0 }?.frame
    }

    /// The icon this menu hangs under, the clicked one if it can be: both begin at the same place, or both end there
    /// when the edge of the display is near. Petit Mac's other menus, those in the menu bar and in its window, hang
    /// under none.
    func icon(over menu: NSRect, clicked: One?) -> One? {
        let icons = all.filter { $0.layer == Windows.icons }
        let same = icons.filter { $0.number == clicked?.number }
        return (same + [clicked].compactMap { $0 } + icons).first {
            // the menu bar can still be sliding in
            abs($0.frame.minY - menu.maxY) < 40
                && min(abs($0.frame.minX - menu.minX), abs($0.frame.maxX - menu.maxX)) < 8
        }
    }

    /// The same since macOS 27, where only the place of the click is known. That menu is told from Petit Mac's other
    /// ones by its width: it opens where you clicked, or ends at the edge of the display when that is near.
    static func opened(_ menu: NSRect, by p: NSPoint, displays: [NSRect]) -> Bool {
        guard let display = displays.first(where: { NSMouseInRect(p, $0, false) }), abs(menu.width - size.width) < 2,
            abs(display.maxY - menu.maxY - 32) < 14
        else { return false }
        return p.x > menu.minX - 6 && p.x < (menu.maxX > display.maxX - 14 ? display.maxX : menu.minX + 38)
    }

    static let size = NSSize(width: 276, height: 160)  // of Petit Mac's own small menu

    /// What the pointer is on, in the menu bar.
    enum Place: Equatable {
        case covered
        case icon(One)
        case other
    }

    /// While you play, the game covers the menu bar and gets the clicks.
    func icon(at p: NSPoint, isGame: (pid_t) -> Bool) -> Place {
        guard let front = all.first(where: { $0.alpha > 0 && $0.owner != getpid() && $0.has(p) }) else { return .other }
        if front.layer == Windows.icons { return .icon(front) }
        return front.layer > Windows.icons && isGame(front.owner) ? .covered : .other
    }

    /// Which icons are probably Petit Mac's, before anybody has clicked one. Since macOS 26 all icons belong to Control
    /// Center. It draws them right after the app has made its first windows, one for each display, so their numbers
    /// follow closely. With more than one candidate on a display we rather don't know.
    func probableIcons(of petitMac: Set<pid_t>, displays: [NSRect]) -> Set<Int> {
        guard let first = all.filter({ petitMac.contains($0.owner) }).map(\.number).min() else { return [] }
        let near = all.filter { $0.layer == Windows.icons && $0.number > first && $0.number <= first + 40 }
        let sorted = displays.map { display in
            near.filter {
                $0.frame.midX >= display.minX && $0.frame.midX < display.maxX && $0.frame.midY > display.minY
                    && $0.frame.midY <= display.maxY
            }
        }
        return Set(sorted.filter { $0.count == 1 }.map { $0[0].number })
    }

    /// These icons and their copies. With two displays every icon has two windows: its own in the menu bar of the
    /// display you are working on, and a copy in the other one. macOS swaps the two rows when the other display becomes
    /// the active one, and always lists both. They hold the same icons in the same order from the right end, so the
    /// copy has the same number of icons on its right, each as wide as here. A row that has one of `icons` already
    /// needs no other: while macOS adds an icon, the rows can differ for a moment.
    func copies(of icons: Set<Int>, displays: [NSRect]) -> Set<Int> {
        let rows = displays.map { display in
            all.filter {
                $0.layer == Windows.icons && $0.frame.height < 60 && $0.frame.midX >= display.minX
                    && $0.frame.midX < display.maxX && abs($0.frame.maxY - display.maxY) < 40
            }
            .sorted { $0.frame.minX > $1.frame.minX }
        }
        var found = icons
        for row in rows {
            guard let place = row.firstIndex(where: { icons.contains($0.number) }) else { continue }
            for other in rows
            where other.count > place && !other.contains(where: { icons.contains($0.number) })
                && zip(row[...place], other[...place]).allSatisfy({ abs($0.frame.width - $1.frame.width) < 1.5 })
            { found.insert(other[place].number) }
        }
        return found
    }

    /// The icon that lies now where this one was, if it is one of `its`: that display has become the active one. The
    /// old one is in the other menu bar then, which can be hidden.
    func successor(of old: One, among its: Set<Int>) -> One? {
        all.first {
            $0.layer == Windows.icons && $0.number != old.number && its.contains($0.number)
                && abs($0.frame.minX - old.frame.minX) < 2 && abs($0.frame.minY - old.frame.minY) < 40
        }
    }
}
