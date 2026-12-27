import AppKit
import SwiftUI

/// The small window with the panel. The search field over the game uses one, too. It takes the keyboard without
/// bringing Petit Boost to the front, so the app you were using stays active.
final class PanelWindow: NSPanel {
    private var top = NSPoint.zero  // a point of its upper edge that stays where it is
    private var share = 0.5  // where on that edge: 0 the left corner, 0.5 the middle
    private var room = NSRect.zero  // the part of the display it has to stay in
    private(set) var touched = Date.distantPast  // the last click in it
    var escaped: () -> Void = {}  // Esc was pressed
    var left: () -> Void = {}  // the keyboard went somewhere else
    // for tests: nobody can see it. Then it must not take the keyboard away from the app you are using either
    private let unseen: Bool
    override var canBecomeKey: Bool { !unseen }

    /// Buttons react to the first click even when the panel does not have the keyboard.
    private final class Content<V: View>: NSHostingView<V> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    /// It is in front of all other apps' windows. Not the same as `NSApp.isActive`, which is also true when only the
    /// panel has the keyboard.
    static var isAppInFront: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() }

    init(unseen: Bool) {
        self.unseen = unseen
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Panel.width, height: 400),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        if unseen {
            alphaValue = 0
            ignoresMouseEvents = true
        }
        title = "Petit Boost"
        // one step above Petit Mac's own menu
        level = NSWindow.Level(NSWindow.Level.popUpMenu.rawValue + 1)
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isRestorable = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        appearance = NSAppearance(named: .darkAqua)
    }

    func show(_ model: Model) {
        let view = Content(rootView: Panel(model: model).environment(\.controlActiveState, .key))
        let size = view.fittingSize
        view.sizingOptions = []  // from now on the size is set in `fit`
        contentView = view
        // before the next line: there the panel tells its real size
        model.resized = { [weak self] size in DispatchQueue.main.async { self?.fit(size) } }
        setContentSize(size)
    }

    /// The picture of an open panel needs a lot of memory, so nothing of it is kept.
    func clear(_ model: Model) {
        orderOut(nil)
        model.resized = { _ in }
        contentView = nil
    }

    func put(under point: NSPoint, share: Double = 0.5, in room: NSRect) {
        top = point
        self.share = share
        self.room = room
        fit(frame.size)
    }

    /// Keeps the upper edge where it is and stays on the display.
    private func fit(_ size: NSSize) {
        guard size.height > 1 else { return }
        // you may have dragged it
        if isMovableByWindowBackground, isVisible {
            top = NSPoint(x: frame.midX, y: frame.maxY)
            room = screen?.visibleFrame ?? room
        }
        let x = min(max(top.x - size.width * share, room.minX), room.maxX - size.width)
        let y = max(min(top.y, room.maxY) - size.height, room.minY)
        let place = NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
        if place != frame { setFrame(place, display: true) }
        invalidateShadow()  // it follows the shape of what is drawn
    }

    override func sendEvent(_ event: NSEvent) {
        if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) { touched = Date() }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) { escaped() }
    override func resignKey() {
        super.resignKey()
        left()
    }

    // Its switches keep their color while Petit Mac's menu under it has the keyboard.
    @objc func hasKeyAppearance() -> Bool { true }
    @objc func hasMainAppearance() -> Bool { true }
    @objc func _hasActiveAppearance() -> Bool { true }
}

/// The panel at the top of the screen. There is only one icon for everything: Petit Mac's. Nothing can be added to its
/// small menu from outside, so our panel, which holds all of that menu and our switches, takes its place: when you
/// click the icon, the panel lies over that menu. With Option held down you get Petit Mac's own menu.
/// With the switch "Steady menu bar icon" there is a second icon, our own one, and the panel opens under both of them.
final class MenuBar: NSObject {
    let model: Model
    let steady: SteadyIcon  // our own icon
    private(set) var isOpen = false
    var opened: () -> Void = {}  // by you, not by news
    var closed: () -> Void = {}
    var say: (String) -> Void = { _ in }  // what became of the first clicks on the icon, for the log
    var heard: (NSPoint, _ command: Bool) -> Void = { _, _ in }  // a click in another app, while Petit Mac is open

    private lazy var window = PanelWindow(unseen: unseen)
    private lazy var lid = Lid(unseen: unseen)
    var lidFrame: NSRect? { lid.isVisible ? lid.frame : nil }  // for the tests: where it lies at this moment
    private let unseen: Bool  // for tests: the panel can't be seen
    private var clicks: Any?, since = Date.distantPast
    private(set) var isListening = false  // to the clicks
    private var isTold = false  // macOS has told us about a click on an icon, so it does that
    private var counter: Timer?, counted: UInt32 = 0
    private var isReady = false  // the panel is drawn, but not shown yet
    private var watching = false  // Petit Mac is open, so its icon is there
    private var programs: Set<pid_t> = []  // Petit Mac
    // the numbers of its icon, one for each display: known, because its menu has opened there
    private var icons: Set<Int> = []
    private var likely: Set<Int> = []  // the same, only guessed
    // from the lower left corner of the icon to the upper left corner of its menu
    private var offset = NSPoint(x: 1, y: -2)
    private var lines = 0  // so many of them were written down
    // counts the clicks on the menu bar, so that an old search ends when a new one begins
    private var turn = 0
    private var hit = NSPoint.zero  // where you clicked in the menu bar
    private var isUnderOurs = false  // the panel hangs under our own icon
    private var isInCorner = false  // there was no icon to hang it under
    private var wasSeen: Bool?  // our own icon is really there; nil: not known yet
    private var asked = Date.distantPast  // since then it should be there, or then it was last seen
    private var shown = Date.distantPast  // then it was put there
    private var isUntold = false  // macOS 27 doesn't tell where it is
    private var isElsewhere = false  // you clicked it, but AppKit has another place for it
    private var hasHeard = false  // macOS has told us of a click in another app
    // counts the looks after it, so that an old one ends when a new one begins
    private var round = 0
    private var helped = Date.distantPast  // then a click on it was only heard of
    private var dropped = Date.distantPast  // then pressing the button in the menu bar closed the panel under it
    private var byClick = Date.distantPast  // then a click on an icon last opened or moved the panel
    // then the panel came only a moment after the click, because macOS had kept that to itself
    private var late = Date.distantPast

    // The tests put their own things here.
    var isOneWindow = SteadyIcon.isInOneWindow  // a whole menu bar is one window
    var look: (_ hidden: Bool) -> Windows = { Windows.now(hidden: $0) }
    var displays: () -> [(all: NSRect, free: NSRect)] = { NSScreen.screens.map { ($0.frame, $0.visibleFrame) } }
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    var buttons: () -> Int = { NSEvent.pressedMouseButtons }
    var keysDown: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    var howManyClicks: () -> UInt32 = {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
    }
    lazy var petitMac: () -> Set<pid_t> = { [places = model.places] in PetitMac.programs(places) }
    lazy var isGame: (pid_t) -> Bool = { [places = model.places] in Playing(places).wine.contains($0) }
    lazy var openSettings: () -> Void = { [places = model.places] in IconHint.openSettings(places) }

    init(_ model: Model, unseen: Bool = false) {
        self.model = model
        self.unseen = unseen
        steady = SteadyIcon(isReal: !unseen)
        super.init()
        steady.pressed = { [weak self] in self?.pressed() }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(displaysChanged), name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
    }

    private func see(_ hidden: Bool = false) -> Windows {
        isOneWindow ? look(hidden).with(ours, displays: displays().map(\.all)) : look(hidden)
    }

    // MARK: Petit Mac's icon

    /// Petit Mac was opened or closed.
    func watch(_ isThere: Bool) {
        guard isThere != watching else { return }
        watching = isThere
        turn += 1
        lines = 0
        icons = []
        likely = []
        programs = []
        listen()
        if isThere { place(.free) } else { leave() }  // news can be faster than the icon
    }

    /// Clicks that go to other apps. That is all we hear of them, and only while Petit Mac or the panel is open or our
    /// own icon is there.
    private func listen() {
        isListening = watching || isOpen || steady.isShown
        let wanted = !unseen && isListening
        if !wanted, let clicks {
            NSEvent.removeMonitor(clicks)
            self.clicks = nil
        }
        if wanted, clicks == nil {
            // other buttons don't close Petit Mac's menu either
            clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] in
                // once, because Apple doesn't promise it
                if let self, !hasHeard {
                    hasHeard = true
                    say("macOS tells us when and where you click")
                }
                // it has no window here, so this is a place on the displays
                self?.clicked($0.modifierFlags, left: $0.type == .leftMouseDown, at: $0.locationInWindow)
                if $0.type == .leftMouseDown { self?.heard($0.locationInWindow, $0.modifierFlags.contains(.command)) }
            }
        }
        let unsure = !unseen && watching && !isTold && !SteadyIcon.isPossible  // since macOS 26 it tells us
        if !unsure {
            counter?.invalidate()
            counter = nil
        }
        if unsure, counter == nil {
            counted = howManyClicks()
            counter = .scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in self?.count() }
        }
    }

    /// Apple doesn't say whether we hear of clicks on another app's icon. Until that has happened once, we also look at
    /// the number of clicks, which macOS tells everybody.
    func count() {
        let now = howManyClicks()
        guard now != counted else { return }
        counted = now
        if !isOpen { clicked(keysDown(), told: false) }
    }

    func clicked(_ keys: NSEvent.ModifierFlags = [], left: Bool = true, told: Bool = true, at place: NSPoint? = nil) {
        dropped = .distantPast
        let p = place ?? pointer()
        let isOnBar = displays().contains {
            NSMouseInRect(p, NSRect(x: $0.all.minX, y: $0.all.maxY - 40, width: $0.all.width, height: 40), false)
        }
        // it tells us itself
        if isOnBar, steady.isShown, case .icon(let one) = see().icon(at: p, isGame: isGame), isOurs(one) {
            // macOS draws all icons, so we hear of clicks on the others too
            if told, !isTold {
                isTold = true
                listen()
            }
            if !keys.contains(.command), !(isOpen && isUnderOurs && icon.map(one.frame.intersects) == true) {
                turn += 1
                forgetPrepared()
                expectPress(turn, on: one.frame)
            }
            return
        }
        let its = isOpen && isUnderOurs ? icon : nil
        let isAsleep =
            isOneWindow && isOnBar && steady.isShown && !keys.contains(.command) && !ours.contains { isBeside($0, p) }
            && see().isBar(at: p)
        defer {
            if isOneWindow, isOnBar, !isOpen, let its, isBeside(its, p) { dropped = Date() }
            if isAsleep { expectWaking(turn, p) }
        }
        // most clicks end here, and nobody waits for the panel any more
        guard isOnBar, watching else {
            if told {
                turn += 1
                forgetPrepared()
            }
            leaveUnlessNews()
            return
        }
        recognize()
        hit = p
        let now = see()
        let icon = now.icon(at: p, isGame: isGame)
        let menu = now.menu(of: programs)
        if told, !isTold, case .icon = icon {
            isTold = true
            listen()
            if left, counted == howManyClicks() { return }  // `count` was faster
        }
        turn += 1
        forgetPrepared()
        // With Command an icon is moved. With Option you want Petit Mac's own menu.
        guard icon != .covered, keys.isDisjoint(with: [.command, .option]) else {
            leaveUnlessNews()
            return
        }
        // for example on macOS 15, where each app draws its own icon
        guard case .icon(let one) = icon else {
            leaveUnlessNews()
            wait(for: nil, not: menu, opened: false, turn)
            return
        }
        if left, menu == nil, icons.contains(one.number) {
            open(.main, at: .icon(one.frame))
            tell("The panel opened with the click on the icon")
        } else {
            leaveUnlessNews()
            if left, menu == nil, likely.contains(one.number), !isOpen { prepare(.main) }
        }
        wait(for: one, not: menu, opened: isOpen, turn)
    }

    private func recognize() {
        let running = petitMac()
        // also when it was opened again in the meantime
        if running != programs {
            programs = running
            icons = []
            likely = []
        }
        guard likely.isEmpty else { return }
        let all = withoutOurs(see(true))
        let places = displays().map(\.all)
        if icons.isEmpty {
            likely = all.copies(of: all.probableIcons(of: programs, displays: places), displays: places)
        } else {
            icons = all.copies(of: icons, displays: places)
        }
    }

    /// Looks until Petit Mac's menu is there, and lays the panel over it. `old`: its menu was already open, and this
    /// click closes it or moves it to another display. `opened`: the panel is already there. If you have closed it
    /// again in the meantime, it does not come back.
    private func wait(for icon: Windows.One?, not old: NSRect?, opened: Bool, from start: Date = Date(), _ mine: Int) {
        guard mine == turn, watching else { return }
        let age = abs(start.timeIntervalSinceNow)
        let now = see()
        let known = steady.isShown ? icons : icons.union(likely)
        if isOneWindow, let menu = now.menu(of: programs), menu != old || age > 0.4,
            Windows.opened(menu, by: hit, displays: displays().map(\.all))
        {
            open(.main, at: .menu(menu))
            tell("The panel opened over Petit Mac's menu, \(Int(age * 1000)) ms after the click")
            follow(mine)
            return
        }
        // An old menu that is still there after a while was opened by this click: we heard of it late, or the icon
        // closed its menu and opened it again.
        if let menu = now.menu(of: programs), let its = now.icon(over: menu, clicked: icon),
            menu != old || (age > 0.4 && its.frame == icon?.frame)
        {
            if its.number == icon?.number {
                // the guess for the other display is right as well
                if likely.contains(its.number) { icons.formUnion(likely) }
                likely = []
                icons.insert(its.number)
                offset = NSPoint(x: menu.minX - its.frame.minX, y: menu.maxY - its.frame.minY)
            }
            let isFirst = !isOpen
            open(.main, at: .menu(menu))
            if isFirst {
                tell(
                    "The panel opened over Petit Mac's menu, \(Int(age * 1000)) ms after the click (\(isTold ? "which macOS told us about" : "noticed by counting"))"
                )
            }
            follow(mine)
        } else if age > 0.3, now.menu(of: programs) == nil, let icon, known.contains(icon.number),
            see(true).successor(of: icon, among: known) != nil
        {
            // It was the copy of the icon, on the display you were not working on. macOS only makes that display the
            // active one then, and the menu does not come. For you a click is a click. Over a full screen app the menu
            // bar can be on its way up again by now.
            guard !opened || isOpen else { return }
            if !isOpen { late = Date() }
            model.look()  // now another app is in front, so there is a way back to the game
            open(.main, at: .alone(icon.frame))
            tell("The panel opened without Petit Mac's menu, because the click only made this display the active one")
        } else if age < 1.5 {
            DispatchQueue.main.asyncAfter(deadline: .now() + (age < 0.4 && !isOneWindow ? 0.008 : 0.04)) {
                [weak self] in self?.wait(for: icon, not: old, opened: opened, from: start, mine)
            }
        } else {
            // it is another app's icon
            if let icon, old == nil, likely.remove(icon.number) != nil {
                tell("A click on what looked like Petit Mac's icon, but its menu did not come")
            }
            forgetPrepared()
        }
    }

    private func tell(_ text: String) {
        if lines < 4 {
            lines += 1
            say(text)
        }
    }

    /// While Petit Mac's menu is open under the panel it has the keyboard, so Esc closes that one, and the panel goes
    /// with it. A click in the panel closes that menu too, but then the panel stays. We can hear of that click a little
    /// later than Petit Mac, so we look twice.
    private func follow(_ mine: Int, wasThere: Bool = false) {
        guard isOpen, mine == turn, model.page != .news else { return }
        let isThere = see().menu(of: programs) != nil
        if !isThere, window.touched >= since { return }
        if !isThere, !wasThere {
            leave()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in self?.follow(mine, wasThere: isThere) }
    }

    // MARK: the panel

    enum Spot {
        case menu(NSRect)  // over Petit Mac's menu
        case icon(NSRect)  // where that menu will be
        case alone(NSRect)  // where that menu would be, but it does not come: the panel takes the keyboard
        case ours(NSRect)  // under our own icon: there is no menu either
        case free  // nobody clicked the icon: under it, or in the corner when it is not to be seen
        var takesKeyboard: Bool {
            switch self {
            case .alone, .ours, .free: true
            case .menu, .icon: false
            }
        }
    }

    /// `.news` opens by itself: a click somewhere else does not close it.
    func open(_ page: Model.Page, at spot: Spot = .free) {
        guard !model.working else { return }
        if case .gone = model.page, isOpen { return }
        // you are using the panel, and it shows the news too
        if page == .news, isOpen, model.page != .news {
            model.look()
            return
        }
        let isFirst = !isOpen
        if isFirst {
            prepare(page)
        } else if model.page != page {
            model.problem = nil
            model.page = page
            model.look()
        }
        if isFirst {
            isOpen = true
            isReady = false
            window.escaped = { [weak self] in self?.leave() }
            window.left = { [weak self] in
                // Not right at the start: the program that asked for the panel ends, and another app comes to the
                // front. Nor right after a click in the panel: that closes Petit Mac's menu, which gives the keyboard
                // back.
                if let self, model.page == .main, abs(since.timeIntervalSinceNow) > 1,
                    abs(window.touched.timeIntervalSinceNow) > 0.5
                {
                    leave()
                }
            }
            listen()
        }
        // also when it only moves to the other display: there Petit Mac's menu opens and takes the keyboard
        since = Date()
        if case .free = spot {} else { byClick = since }
        place(spot)
        if unseen {
            window.orderBack(nil)
        } else if !page.comesByItself, spot.takesKeyboard {
            window.makeKeyAndOrderFront(nil)
        } else if isFirst {
            window.orderFrontRegardless()
        }
        if isFirst, page != .news { DispatchQueue.main.async { [weak self] in self?.opened() } }
    }

    /// Draws the panel, which takes longer than showing it.
    private func prepare(_ page: Model.Page) {
        if isReady, model.page == page { return }
        model.problem = nil
        model.page = page
        model.look()
        window.show(model)
        isReady = true
    }

    /// What was drawn for one click would be old at the next one.
    private func forgetPrepared() {
        if isReady {
            isReady = false
            window.clear(model)
        }
    }

    private func leaveUnlessNews() { if isOpen, !model.page.stays { leave() } }

    /// Closes the panel, but not while it works and not before the last words were read.
    func leave() {
        guard !model.working else { return }
        if case .gone = model.page { return }
        close()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false  // first, because closing takes the keyboard away and that would close it again
        window.clear(model)
        lid.orderOut(nil)
        isUnderOurs = false
        isElsewhere = false
        steady.light(false)
        listen()
        model.page = .main
        model.problem = nil
        closed()
    }

    /// The news stays: Petit Mac's window can be on another Space, and opening it leads there. The panel stays while
    /// Petit Mac's menu is still under it, for example when only the other display has changed. It also stays right
    /// after a click on the icon: that can make its display the active one, and macOS calls that another Space too.
    @objc private func spaceChanged() {
        if abs(byClick.timeIntervalSinceNow) > 1, see().menu(of: programs) == nil { leaveUnlessNews() }
    }

    private(set) var icon: NSRect?  // the one under the lid

    private func place(_ spot: Spot) {
        guard isOpen else { return }
        isInCorner = false
        var isUnderOurs = false
        switch spot {
        case .menu(let menu):
            // It is found by its place, because the icons change their numbers when the click makes another display the
            // active one.
            icon =
                isOneWindow
                ? iconOver(menu)
                : look(false).all.first {
                    $0.layer == Windows.icons && abs($0.frame.minX + offset.x - menu.minX) < 1
                        && abs($0.frame.minY + offset.y - menu.maxY) < 1
                }?.frame
            put(over: menu)
        case .icon(let frame), .alone(let frame):
            icon = frame
            put(over: expected(frame, isOurs: isOurs(frame)))
        case .ours(let frame):
            icon = frame
            isUnderOurs = true
            put(over: expected(frame, isOurs: true))
        case .free:
            icon = visibleIcon()
            isUnderOurs = icon.map(isOurs) == true
            if let icon {
                put(over: expected(icon, isOurs: isUnderOurs))
            } else if let display = displays().first(where: { NSMouseInRect(pointer(), $0.all, false) })
                ?? displays().first
            {
                window.put(
                    under: NSPoint(x: display.free.maxX - 8, y: display.free.maxY - 4), share: 1, in: display.free)
                isInCorner = true
            }
        }
        followOurs(isUnderOurs || icon.map(isOurs) == true)
        lid.clicked = { [weak self] in self?.pressedLid() }
        if let icon, hasLid {
            lid.setFrame(icon, display: true)
            lid.orderFrontRegardless()
        } else {
            lid.orderOut(nil)
        }
    }

    /// Our own icon has a lid only where AppKit says at this moment that it is. Anywhere else, the lid could take
    /// another app's clicks.
    var hasLid: Bool { isOpen && icon.map { !isOneWindow || !isUnderOurs || isOurs($0) } == true }
    /// Both on the same display.
    private func isBeside(_ frame: NSRect, _ p: NSPoint) -> Bool {
        displays().contains { $0.all.intersects(frame) && NSMouseInRect(p, $0.all, false) }
    }

    /// A second click on the icon closes the panel. Not when the panel came late: then you may have clicked again
    /// because nothing had happened yet.
    func pressedLid() {
        counted = howManyClicks()  // this one is ours
        if model.page.stays { open(.main) } else if abs(late.timeIntervalSinceNow) > 0.5 { leave() }
    }

    /// The icon this menu of Petit Mac hangs under, where only the menu is known. At the edge of the display nobody can
    /// say which one it is.
    private func iconOver(_ menu: NSRect) -> NSRect? {
        guard let display = displays().first(where: { $0.all.intersects(menu) })?.all, menu.maxX < display.maxX - 14
        else { return nil }
        return NSRect(x: menu.minX - 1, y: menu.maxY + 2, width: 32, height: display.maxY - menu.maxY - 2)
    }

    /// Where Petit Mac's menu opens under this icon. Under our own one there is none, but the panel keeps the same
    /// distances.
    private func expected(_ icon: NSRect, isOurs: Bool = false) -> NSRect {
        let size = Windows.size
        if isOurs {
            let edge = displays().first { $0.all.intersects(icon) }?.all.maxX ?? .infinity
            return NSRect(
                x: min(icon.minX + 1, edge - 10 - size.width), y: icon.minY - 2 - size.height, width: size.width,
                height: size.height)
        }
        return NSRect(
            x: icon.minX + offset.x, y: icon.minY + offset.y - size.height, width: size.width, height: size.height)
    }

    /// The panel is wider and higher than that menu, and begins a little further out, because its corners are rounder.
    /// So it covers the menu completely, also when that had to move away from the edge of the display.
    private func put(over menu: NSRect) {
        // it can reach into the next one
        guard
            let display = displays().first(where: { NSMouseInRect(NSPoint(x: menu.minX, y: menu.maxY), $0.all, false) })
        else { return }
        let room = NSRect(
            x: display.all.minX, y: display.free.minY, width: display.all.width,
            height: display.all.maxY - display.free.minY)
        window.put(
            under: NSPoint(x: min(menu.minX - 2, max(room.maxX - 8, menu.maxX + 2) - Panel.width), y: menu.maxY + 2),
            share: 0, in: room)
    }

    /// Petit Mac's icon on the display with the pointer, or else on another one, as long as nothing covers it. Our own
    /// icon comes first. Where we have or had one, a guess is not enough: Petit Mac's can be hidden, and then the guess
    /// is another app's icon.
    private func visibleIcon() -> NSRect? {
        if steady.isShown, let ours = nearest(visible(isOurs)) { return ours }
        guard watching else { return nil }
        recognize()
        let known = steady.isShown || model.page == .icon(.off) ? icons : icons.union(likely)
        return nearest(visible { known.contains($0.number) })
    }

    /// The windows on a display. Without room an icon can lie off all displays.
    private func there(_ now: Windows, _ isIt: (Windows.One) -> Bool) -> [Windows.One] {
        now.all.filter { one in
            isIt(one)
                && displays().contains { NSMouseInRect(NSPoint(x: one.frame.midX, y: one.frame.midY), $0.all, false) }
        }
    }

    private func visible(_ isIt: (Windows.One) -> Bool) -> [NSRect] {
        let now = see()
        return there(now, isIt).filter { one in
            now.all.first {
                $0.alpha > 0 && $0.owner != getpid() && $0.has(NSPoint(x: one.frame.midX, y: one.frame.midY))
            } == one
        }.map(\.frame)
    }

    private func nearest(_ icons: [NSRect]) -> NSRect? {
        let p = pointer()
        let here = displays().first { NSMouseInRect(p, $0.all, false) }?.all
        return icons.first { here?.intersects($0) == true } ?? icons.first
    }

    @objc private func displaysChanged() {
        icons = []
        likely = []  // macOS draws all icons anew
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.place(.free) }
    }

    var frame: NSRect? { isOpen ? window.frame : nil }

    // MARK: our own icon

    /// It is there while Petit Mac or the game is open, if the switch is on.
    func showOurs(_ isWanted: Bool) {
        guard isWanted != steady.isShown else { return }
        if isWanted {
            steady.show(true)
            asked = Date()
            shown = asked
            wasSeen = nil
            isUntold = false
            lookAfterOurs()
        } else {
            steady.show(false)
            letGoOfOurs()
        }
        likely = []  // the guess leaves out our own icon, so it can be another one now
        listen()
    }

    /// Our own icon has gone. From now on another app's icon is there, or nothing.
    private func letGoOfOurs() {
        isElsewhere = false
        if isUnderOurs {
            isUnderOurs = false
            icon = nil
            lid.orderOut(nil)
        }
    }

    /// You have used the switch: the panel says what is left for you to do. It stays where it is.
    func explainOurs(_ isOn: Bool) {
        turn += 1  // it no longer goes with Petit Mac's menu
        let page = Model.Page.icon(
            !isOn ? .off : !steady.isShown ? .later : wasSeen == false || isUntold ? .missing : .new)
        if isOpen, !model.working {
            model.problem = nil
            model.page = page
        } else if isOn {
            open(page)
        }
        // only when our icon is gone from the menu bar, or the panel could hang under it
        else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.open(page) }
        }
        if isOn { openSettings() }
    }

    /// macOS draws our icon, but its windows are in our program too, at the same places.
    private var ours: [NSRect] { steady.isShown ? steady.frames() : [] }
    private func isOurs(_ frame: NSRect) -> Bool {
        ours.contains { abs($0.midX - frame.midX) < 3 && abs($0.midY - frame.midY) < 6 }
    }
    private func isOurs(_ one: Windows.One) -> Bool { one.layer == Windows.icons && isOurs(one.frame) }
    private func withoutOurs(_ now: Windows) -> Windows {
        steady.isShown ? Windows(now.all.filter { !isOurs($0) }) : now
    }

    /// We have heard of a click on our own icon, so the icon should tell us as soon as the button is up again. If it
    /// doesn't, macOS has kept the click to itself, perhaps to make another display the active one. For you a click is
    /// a click.
    private func expectPress(_ mine: Int, on icon: NSRect, up: Date? = nil) {
        guard mine == turn, steady.isShown else { return }
        let isDown = buttons() != 0
        if !isDown, up == nil, !NSMouseInRect(pointer(), icon, false) { return }  // let go somewhere else
        if !isDown, let up, abs(up.timeIntervalSinceNow) > 0.3 {
            tell("Our own icon was clicked, but macOS did not tell it")
            // there we can't see whether another app's icon lies here by now
            if !isOneWindow {
                pressed()
                helped = Date()
                late = helped
            }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            self?.expectPress(mine, on: icon, up: isDown ? nil : up ?? Date())
        }
    }

    /// On macOS 27 the menu bar of a display you are not working on is only a picture. A click there makes that display
    /// the active one and goes no further, and only then AppKit tells where our icon is on it. For you a click is a
    /// click.
    private func expectWaking(_ mine: Int, _ p: NSPoint, from start: Date = Date()) {
        let age = abs(start.timeIntervalSinceNow)
        guard mine == turn, steady.isShown, age < 1.5 else { return }
        if age > 0.4, buttons() == 0, let here = visible(isOurs).first(where: { NSMouseInRect(p, $0, false) }) {
            tell("The panel opened with our own icon, although the click only made this display the active one")
            helped = Date()
            late = helped
            isElsewhere = false
            model.look()
            open(.main, at: .ours(here))
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.expectWaking(mine, p, from: start)
        }
    }

    /// Our own icon was clicked. There is no menu of Petit Mac here. Normally the second click hits the lid and never
    /// comes here.
    private func pressed() {
        guard abs(helped.timeIntervalSinceNow) > 1 else { return }  // the same click, only late
        guard abs(dropped.timeIntervalSinceNow) > 1 else { return }  // the same click has just closed it
        turn += 1  // nobody waits for Petit Mac's menu any more
        let p = pointer()
        let all = ours
        isElsewhere = false
        guard
            let here = all.first(where: { NSMouseInRect(p, $0, false) }) ?? (isOneWindow ? under(p, all) : nil)
                ?? nearest(all)
        else {
            open(.main)
            return
        }
        if isOpen, isUnderOurs, icon == here || isOneWindow && icon.map({ isBeside($0, p) }) == true, !model.page.stays
        {
            leave()
        } else {
            tell("The panel opened with our own icon")
            open(.main, at: .ours(here))
        }
    }

    /// The pointer is in the menu bar, but not where AppKit says that our icon is. You may have moved it since the
    /// click. Otherwise the pointer knows better.
    private func under(_ p: NSPoint, _ all: [NSRect]) -> NSRect? {
        guard
            let display = displays().first(where: {
                NSMouseInRect(p, NSRect(x: $0.all.minX, y: $0.all.maxY - 40, width: $0.all.width, height: 40), false)
            })
        else { return nil }
        let its = all.first { $0.intersects(display.all) }
        if let its, abs(its.midX - p.x) < 60 { return its }
        isElsewhere = true
        tell(
            "Our own icon was clicked at \(Int(p.x)),\(Int(p.y)), but \(its.map { "AppKit says that it is at \(Int($0.minX))" } ?? "AppKit doesn't know it there")"
        )
        let height = min(max(display.all.maxY - display.free.maxY, 24), 40)
        let width = all.first?.width ?? 34
        return NSRect(x: p.x - width / 2, y: display.all.maxY - height, width: width, height: height)
    }

    /// The panel has got its place. Our own icon is lit up while it is under that.
    private func followOurs(_ isNow: Bool) {
        let before = isUnderOurs
        isUnderOurs = isNow
        // later, because macOS turns the light off after a click
        if isUnderOurs || before {
            DispatchQueue.main.async { [weak self] in self.map { $0.steady.light($0.isUnderOurs) } }
        }
        lookAfterOurs()
    }

    /// Our own icon needs a moment to find its place, it moves when others come and go, and you can switch it off in
    /// System Settings. So we look again now and then, but only until we have seen it, and while the panel is open.
    private func lookAfterOurs() {
        round += 1
        if wasSeen == true { asked = Date() }
        lookAfterOurs(round)
    }

    private func lookAfterOurs(_ mine: Int) {
        guard mine == round, steady.isShown else { return }
        let bar = see()
        if !there(bar, isOurs).isEmpty {
            if wasSeen != true, !isOneWindow || abs(shown.timeIntervalSinceNow) > 1.5 {
                wasSeen = true
                say("Our own icon is in the menu bar" + (isOneWindow ? ", says AppKit: \(steady.story)" : ""))
            }
            asked = Date()
        } else if isOneWindow {  // nobody can see from outside whether it is there
            if wasSeen == nil, !isUntold, abs(asked.timeIntervalSinceNow) > 3 {
                isUntold = true
                say("Our own icon is not to be seen in the menu bar. AppKit says: \(steady.story)")
            }
        } else if wasSeen != false, abs(asked.timeIntervalSinceNow) > 3,
            wasSeen == nil || bar.all.contains(where: { $0.layer == Windows.icons })
        {
            // a full screen can hide all icons
            // there is no room, or it was switched off in System Settings
            wasSeen = false
            say("macOS does not show our own icon in the menu bar")
            letGoOfOurs()
        }
        if isOpen, !model.working {
            // in doubt nobody shall hide the old one
            if case .icon(let hint) = model.page, hint.isOn, let seen = wasSeen ?? (isUntold ? false : nil),
                hint != (seen ? .new : .missing)
            {
                model.page = .icon(seen ? .new : .missing)
            }
            let all = visible(isOurs)
            if isOneWindow, isUnderOurs, hasLid != lid.isVisible {
                if hasLid { lid.orderFrontRegardless() } else { lid.orderOut(nil) }
            }
            // not when the whole menu bar slides away
            if isUnderOurs, let icon,
                let now = all.first(where: { its in
                    displays().contains { $0.all.intersects(its) && $0.all.intersects(icon) }
                }), now.minX != icon.minX, !isElsewhere
            {
                place(.ours(now))
                return
            }
            // the panel was faster than the icon
            if !isUnderOurs, isInCorner || model.page.stays, let now = nearest(all) {
                place(.ours(now))
                return
            }
        }
        guard isOpen || wasSeen == nil && !isUntold else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.lookAfterOurs(mine) }
    }

    /// A window nobody sees, over Petit Mac's icon while the panel is open: the next click on the icon closes the
    /// panel. Without it Petit Mac would get that click and open its own menu again, because a click in the panel has
    /// closed that one.
    private final class Lid: NSPanel {
        var clicked: () -> Void = {}

        private final class Pane: NSView {
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
            override func mouseDown(with event: NSEvent) { (window as? Lid)?.clicked() }
            override func rightMouseDown(with event: NSEvent) { (window as? Lid)?.clicked() }
        }

        init(unseen: Bool) {
            super.init(
                contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            level = NSWindow.Level(NSWindow.Level.popUpMenu.rawValue + 1)
            animationBehavior = .none
            // clicks go through a window that is completely clear
            isOpaque = false
            backgroundColor = NSColor(white: 0, alpha: 0.01)
            hasShadow = false
            ignoresMouseEvents = unseen
            if unseen { alphaValue = 0 }
            isReleasedWhenClosed = false
            hidesOnDeactivate = false
            isRestorable = false
            isExcludedFromWindowsMenu = true
            collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            contentView = Pane()
            setAccessibilityElement(false)
        }

        override var canBecomeKey: Bool { false }
        // it belongs on the menu bar
        override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
    }
}
