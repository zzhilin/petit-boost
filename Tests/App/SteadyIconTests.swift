import AppKit

/// Our own icon in the menu bar.
extension SelfTest {
    /// As above nobody clicks, and no icon appears: the test says where ours is, and when it was pressed.
    func steadyIcon() throws {
        let p = try home("steady")
        let big = NSRect(x: 0, y: 0, width: 2560, height: 1440)
        let small = NSRect(x: 2560, y: 190, width: 1728, height: 1117)
        func one(_ number: Int, _ owner: pid_t, _ layer: Int, _ x: Double, _ y: Double, _ w: Double, _ h: Double)
            -> Windows.One
        {
            Windows.One(number: number, owner: owner, layer: layer, frame: NSRect(x: x, y: y, width: w, height: h))
        }
        let petitMac: pid_t = 85118
        let center: pid_t = 700
        let game: pid_t = 9001
        // Petit Mac's icon on both displays
        let its = [one(28789, center, 25, 1996, 1410, 32, 30), one(28790, center, 25, 3726, 1274, 32, 33)]
        // ours, right next to it
        let ours = [one(28793, center, 25, 1964, 1410, 32, 30), one(28794, center, 25, 3694, 1274, 32, 33)]
        let strange = one(28795, center, 25, 1900, 1410, 32, 30)  // another app's, made right after Petit Mac's
        let rest = [
            one(310, center, 25, 2100, 1410, 38, 30), one(50, 400, 24, 0, 1410, 2560, 30),
            one(51, 400, 24, 2560, 1274, 1728, 33), one(28786, petitMac, 0, 600, 300, 1100, 700),
            one(28780, petitMac, 0, 0, 0, 1, 1),
        ]
        let menu = one(40001, petitMac, 101, 1997, 1240, 276, 168)
        let menuRight = one(40002, petitMac, 101, 3727, 1104, 276, 168)
        func middle(_ one: Windows.One) -> NSPoint { NSPoint(x: one.frame.midX, y: one.frame.midY) }
        // reaches only this program
        func space() {
            NSWorkspace.shared.notificationCenter.post(
                name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
        }
        let both = its + ours + rest
        let elsewhere = NSPoint(x: 900, y: 700)

        NSApplication.shared.setActivationPolicy(.prohibited)
        let bar = MenuBar(Model(p), unseen: true)
        var world = its + rest
        var mouse = middle(its[0])
        var place = ours.map(\.frame)
        var asked = 0
        var pages = 0
        var told: [String] = []
        var kept: Any? = 548.0
        var notes = 0
        bar.isOneWindow = false
        bar.look = { _ in Windows(world) }
        bar.pointer = { mouse }
        bar.petitMac = { [petitMac] }
        bar.isGame = { $0 == game }
        bar.say = { told.append($0) }
        bar.displays = {
            [
                (big, NSRect(x: 0, y: 0, width: 2560, height: 1410)),
                (small, NSRect(x: 2560, y: 190, width: 1728, height: 1084)),
            ]
        }
        bar.steady.frames = {
            asked += 1
            return place
        }
        bar.openSettings = { pages += 1 }
        bar.steady.kept = (
            { kept },
            {
                kept = $0
                notes += 1
            }
        )
        var button = 1
        bar.buttons = { button }  // held down, so that nothing is made up for
        func never(_ seconds: Double = 0.4) -> Bool { !wait(seconds) { bar.isOpen } }
        func isUnder(_ icon: Windows.One) -> Bool {
            bar.isOpen && bar.icon == icon.frame
                && bar.frame.map { abs($0.minX - icon.frame.minX) < 3 && abs($0.maxY - icon.frame.minY) < 3 } == true
        }
        // what we hear of every click
        func click(_ at: NSPoint) {
            mouse = at
            bar.clicked()
        }
        // and what our icon tells by itself
        func press(_ icon: Windows.One) {
            click(middle(icon))
            bar.steady.pressed()
        }
        func away() {
            click(elsewhere)
            world = world.filter { $0.layer != 101 }
        }

        // Switched off: nobody even looks for an icon of ours.
        bar.watch(true)
        click(middle(its[0]))
        world.insert(menu, at: 0)
        check(wait(1) { bar.isOpen }, "switched off, Petit Mac's icon works as ever")
        away()
        bar.open(.news)
        bar.close()
        bar.watch(false)
        check(asked == 0 && told.count == 1, "and nobody looks for an icon of ours")

        // Both icons side by side.
        world = both
        bar.watch(true)
        bar.showOurs(true)
        check(
            wait(1) { told.contains("Our own icon is in the menu bar") } && kept as? Double == 548,
            "switched on, our icon is found")
        click(middle(its[0]))
        check(!bar.isOpen, "the first click on Petit Mac's icon still waits for its menu")
        world.insert(menu, at: 0)
        check(wait(1) { isUnder(its[0]) }, "and the panel covers that")
        away()
        click(middle(its[1]))
        check(
            isUnder(its[1]),
            "the guess for the other display leaves ours out, so there the first click opens the panel at once")
        world.insert(menuRight, at: 0)
        _ = wait(0.3) { false }
        check(isUnder(its[1]), "and it stays there")
        away()
        click(middle(ours[0]))
        check(never(), "a click on our icon that we only hear of does nothing yet")
        bar.steady.pressed()
        check(isUnder(ours[0]) && bar.model.page == .main, "our icon itself opens the panel, right under it")
        bar.clicked()
        check(isUnder(ours[0]), "when we hear of that click only afterwards, it stays")
        bar.steady.pressed()
        check(!bar.isOpen, "the second click closes it")
        press(ours[0])
        press(ours[1])
        check(isUnder(ours[1]), "a click on ours on the other display moves it there")
        click(middle(its[1]))
        world.insert(menuRight, at: 0)
        check(isUnder(its[1]), "one on Petit Mac's moves it over there")
        _ = wait(0.3) { false }
        press(ours[1])
        world = both
        _ = wait(0.4) { false }
        check(isUnder(ours[1]), "and one on ours back again, also when Petit Mac closes its menu then")
        away()
        // near the edge of the display its menu is pushed aside
        let edge = one(28789, center, 25, 2520, 1410, 32, 30)
        let pushed = one(40003, petitMac, 101, 2276, 1240, 276, 168)
        world = [edge] + ours + rest
        click(NSPoint(x: 300, y: 1425))
        world.insert(pushed, at: 0)
        check(
            wait(1) { bar.isOpen } && bar.icon == nil && !wait(0.8) { bar.icon != nil }
                && bar.frame?.contains(pushed.frame) == true,
            "when Petit Mac's menu opens and its icon can't be told, the panel stays over that menu")
        away()
        click(middle(edge))
        world.insert(pushed, at: 0)
        let isOver = wait(1) { bar.frame?.maxX == 2554 }
        press(ours[0])
        check(
            isOver && isUnder(ours[0]),
            "a menu that was pushed aside at the edge of the display changes nothing for ours")
        away()
        let far = one(28793, center, 25, 2400, 1410, 32, 30)
        place = [far.frame]
        world = [far] + rest
        press(far)
        check(
            bar.icon == far.frame && bar.frame?.maxX == 2552,
            "near that edge the panel under ours keeps its distance as well")
        away()
        place = ours.map(\.frame)
        world = both
        click(middle(its[0]))
        world.insert(menu, at: 0)
        check(wait(1) { isUnder(its[0]) }, "Petit Mac's icon is back at its usual place, and so is the panel")
        away()
        check(!bar.isOpen, "a click somewhere else closes it")
        press(ours[0])
        space()
        check(
            isUnder(ours[0]), "another Space right after the click is only the display that has become the active one")
        _ = wait(1.1) { false }
        space()
        check(!bar.isOpen, "any later one closes it")
        press(ours[0])
        place = place.map { $0.offsetBy(dx: 32, dy: 0) }
        world =
            place.enumerated().map { i, f in
                var one = ours[i]
                one.frame = f
                return one
            } + rest
        check(wait(1) { isUnder(world[0]) }, "when another icon goes and ours moves along, the panel follows")
        away()
        place = ours.map(\.frame)
        world = both
        press(ours[0])
        let sliding = place.map { $0.offsetBy(dx: 0, dy: 12) }
        place = sliding
        world =
            ours.map {
                var one = $0
                one.frame.origin.y += 12
                return one
            } + rest
        check(!wait(0.6) { bar.icon != ours[0].frame } && bar.isOpen, "not when the whole menu bar slides away")
        away()
        place = ours.map(\.frame)

        // macOS keeps a click on our icon to itself, or tells us late.
        world = both
        click(middle(ours[1]))
        check(never(0.6), "as long as the button is held down on our icon, nothing happens")
        button = 0
        check(
            !wait(0.25) { bar.isOpen } && wait(0.4) { isUnder(ours[1]) },
            "when the icon itself says nothing after that, the panel opens all the same")
        bar.steady.pressed()
        check(isUnder(ours[1]), "should the icon say it later, the panel stays")
        away()
        _ = wait(1) { false }
        button = 1
        click(middle(ours[1]))
        place = []
        button = 0
        _ = wait(0.1) { false }
        place = ours.map(\.frame)
        check(
            wait(0.5) { isUnder(ours[1]) },
            "also when macOS is just making that display the active one while you let go")
        bar.pressedLid()
        check(isUnder(ours[1]), "clicking again by then does not close the panel")
        _ = wait(0.6) { false }
        bar.pressedLid()
        check(!bar.isOpen, "later it does")
        away()
        _ = wait(1) { false }
        click(middle(ours[1]))
        bar.steady.pressed()
        check(
            isUnder(ours[1]) && !wait(0.6) { !bar.isOpen }, "when the icon says it at once, that is one click, not two")
        bar.clicked()
        check(!wait(0.6) { !bar.isOpen }, "nor when we hear of it only then")
        away()
        button = 1
        click(middle(ours[0]))
        mouse = elsewhere
        button = 0
        check(never(0.6), "letting go somewhere else is no click")
        mouse = middle(ours[0])
        bar.clicked(.command)
        check(never(0.6), "with Command our icon can be moved")
        button = 1

        world = [one(60000, game, 26, 0, 0, 2560, 1440)] + both
        button = 0
        click(middle(ours[0]))
        check(never(0.6), "a click into the game, where our icon lies under it, is none on our icon")
        button = 1

        // Petit Mac's icon is hidden. Nobody else's may be taken for it.
        world = ours + [strange] + rest
        bar.watch(false)
        bar.watch(true)
        click(middle(strange))
        check(never(1.8), "with Petit Mac's icon hidden, another app's is not taken for it")
        told = []
        place = []
        bar.open(.main)
        check(
            bar.isOpen && told.isEmpty,
            "opened at a moment when our icon is not to be seen, nobody jumps to conclusions")
        bar.close()
        place = ours.map(\.frame)
        bar.open(.news)
        check(isUnder(ours[0]) && bar.model.page == .news, "news opens under ours")
        away()
        check(bar.isOpen, "and stays when you click somewhere else")
        press(ours[0])
        check(isUnder(ours[0]) && bar.model.page == .main, "a click on our icon then shows everything")
        away()
        mouse = NSPoint(x: 3000, y: 700)
        bar.open(.main)
        check(isUnder(ours[1]), "opened in another way it comes under the one on the display with the pointer")
        away()
        mouse = elsewhere
        bar.watch(false)
        world = [strange] + rest
        bar.watch(true)
        bar.open(.news)
        check(
            bar.icon == nil && bar.frame.map { $0.maxX == 2552 && $0.maxY == 1406 } == true,
            "news that is faster than our icon opens in the corner, not under another app's icon")
        world = ours + [strange] + rest
        check(wait(1) { isUnder(ours[0]) }, "and moves under ours as soon as that is there")
        bar.close()
        world = [strange] + rest
        bar.showOurs(false)
        bar.explainOurs(false)
        check(
            wait(1) { bar.isOpen } && bar.model.page == .icon(.off) && bar.icon == nil,
            "turned off while the panel is closed, it does not open under another app's icon either")
        bar.leave()
        bar.showOurs(true)

        // Turning it on and off, from the panel under Petit Mac's icon.
        // so early that ours is taken for Petit Mac's
        place = []
        world = ours + rest
        bar.watch(false)
        bar.watch(true)
        click(NSPoint(x: 300, y: 1425))
        bar.showOurs(false)
        world = its + rest
        bar.open(.news)
        check(isUnder(its[0]), "after ours has gone, news opens under Petit Mac's icon again")
        bar.close()
        place = ours.map(\.frame)
        check(notes == 2 && kept as? Double == 548, "whenever our icon goes, we remember where you put it")
        world = its + rest
        bar.watch(false)
        bar.watch(true)
        told = []
        place = []
        bar.open(.main, at: .icon(its[0].frame))
        bar.showOurs(true)
        bar.explainOurs(true)
        check(
            bar.model.page == .icon(.new) && pages == 1 && bar.icon == its[0].frame,
            "turned on, the panel says what to do and opens System Settings")
        _ = wait(0.3) { false }
        place = ours.map(\.frame)
        world = both
        check(wait(1) { isUnder(ours[0]) } && bar.model.page == .icon(.new), "and shows which icon is the new one")
        away()
        space()
        check(bar.isOpen, "it stays while you are busy in System Settings")
        // now you have hidden Petit Mac's, and ours takes its place
        place = its.map(\.frame)
        world =
            zip(ours, its).map {
                var one = $0
                one.frame = $1.frame
                return one
            } + rest
        check(
            wait(1) { bar.icon == its[0].frame && bar.frame?.minX == its[0].frame.minX - 1 },
            "and goes along when ours moves up")
        press(world[0])
        check(bar.model.page == .main && bar.isOpen, "a click on the new icon shows everything")
        bar.showOurs(false)
        bar.explainOurs(false)
        check(
            bar.isOpen && bar.model.page == .icon(.off) && bar.icon == nil && pages == 1,
            "turned off, our icon is gone at once, nothing lies over its neighbour, and the panel reminds you of Petit Mac's own"
        )
        away()
        check(bar.isOpen, "also while you do something about it")
        bar.leave()
        check(!bar.isOpen, "until you have read it")
        world = rest
        place = []
        bar.showOurs(true)
        bar.open(.main)
        bar.explainOurs(true)
        check(
            wait(5) { bar.model.page == .icon(.missing) }
                && told.last == "macOS does not show our own icon in the menu bar",
            "when macOS does not show it, the panel says so instead of telling you to hide the other one")
        place = ours.map(\.frame)
        world = both
        check(wait(1) { bar.model.page == .icon(.new) && isUnder(ours[0]) }, "and it notices when it comes after all")
        place = []
        world = rest.filter { $0.layer != 25 }
        check(!wait(3.5) { bar.model.page != .icon(.new) }, "an app that covers the whole menu bar changes nothing")
        world = both
        place = ours.map(\.frame)
        _ = wait(0.5) { false }
        place = []
        world = its + rest  // you have switched off ours in System Settings, and not Petit Mac's
        check(
            wait(4) { bar.model.page == .icon(.missing) } && bar.isOpen && bar.icon == nil,
            "when you switch off the wrong one in System Settings, the panel says so, and nothing lies over its place any more"
        )
        place = ours.map(\.frame)
        world = both
        check(wait(1) { bar.model.page == .icon(.new) && isUnder(ours[0]) }, "and it notices when you put that right")
        bar.close()
        bar.showOurs(false)
        bar.watch(false)
        bar.explainOurs(true)
        check(
            bar.isOpen && bar.model.page == .icon(.later) && IconHint.later.text.contains("two icons"),
            "without Petit Mac it says that the icon comes later, and to keep the old one until then")
        bar.leave()
        check(
            Fix.shown.contains(.icon) == SteadyIcon.isPossible && Fix.icon.startsOff,
            "the switch is there where macOS can hide icons, and is off at first")
        for hint in [IconHint.new, .later, .missing, .off] {
            check(
                hint.text.contains("System Settings > Menu Bar") && hint.text.count < 200,
                "\"\(hint.title)\": \(hint.text)")
        }
    }

    /// Since macOS 27 nobody can tell from outside where an icon is. Only AppKit says it to the program that owns it.
    func steadyIconInOneWindow() throws {
        let p = try home("steady27")
        let big = NSRect(x: 0, y: 0, width: 2560, height: 1440)
        let small = NSRect(x: 2560, y: 190, width: 1728, height: 1117)
        func one(_ number: Int, _ owner: pid_t, _ layer: Int, _ x: Double, _ y: Double, _ w: Double, _ h: Double)
            -> Windows.One
        {
            Windows.One(number: number, owner: owner, layer: layer, frame: NSRect(x: x, y: y, width: w, height: h))
        }
        let petitMac: pid_t = 85118
        let macOS: pid_t = 1110
        let server: pid_t = 607
        let game: pid_t = 9001
        let displays = [big, small]
        let mac = [
            one(28786, petitMac, 0, 600, 300, 1100, 700), one(28780, petitMac, 0, 0, 1410, 2560, 30),
            one(28781, petitMac, 0, 2560, 1274, 1728, 33),
        ]
        // the display you are working on has one more
        let onBig =
            [
                one(28791, macOS, 25, 0, 1410, 2560, 30), one(50, server, 24, 0, 1410, 2560, 30),
                one(51, server, 24, 2560, 1274, 1728, 33),
            ] + mac
        let onSmall =
            [
                one(28792, macOS, 25, 2560, 1274, 1728, 33), one(51, server, 24, 2560, 1274, 1728, 33),
                one(50, server, 24, 0, 1410, 2560, 30),
            ] + mac
        let ours = [NSRect(x: 1964, y: 1410, width: 34, height: 30), NSRect(x: 3694, y: 1274, width: 34, height: 33)]
        func middle(_ r: NSRect) -> NSPoint { NSPoint(x: r.midX, y: r.midY) }

        let seen = Windows(onBig).with(ours, displays: displays)
        check(
            seen.all.filter { $0.layer == Windows.icons }.map(\.frame) == ours && seen.all.count == onBig.count + 2,
            "only our own icon is an icon, on both displays")
        check(
            ours.allSatisfy { its in
                if case .icon(let one) = seen.icon(at: middle(its), isGame: { _ in false }) {
                    one.frame == its
                } else {
                    false
                }
            }, "it lies in front of the menu bar")
        check(
            seen.icon(at: NSPoint(x: 1000, y: 1425), isGame: { _ in false }) == .other
                && Windows(onBig).with([], displays: displays).icon(at: middle(ours[0]), isGame: { _ in false })
                    == .other,
            "the menu bar itself is none")
        check(seen.probableIcons(of: [petitMac], displays: displays).isEmpty, "and nothing is taken for Petit Mac's")
        let covering = one(60000, game, 26, 0, 0, 2560, 1440)
        check(
            Windows([covering] + onBig).with(ours, displays: displays).icon(at: middle(ours[0]), isGame: { $0 == game })
                == .covered, "the game covers it")

        NSApplication.shared.setActivationPolicy(.prohibited)
        let bar = MenuBar(Model(p), unseen: true)
        var world = onBig
        var mouse = middle(ours[0])
        var place: [NSRect] = []
        var asked = 0
        var told: [String] = []
        var button = 1
        bar.isOneWindow = true
        bar.look = { _ in Windows(world) }
        bar.pointer = { mouse }
        bar.petitMac = { [petitMac] }
        bar.isGame = { $0 == game }
        bar.say = { told.append($0) }
        bar.buttons = { button }
        bar.displays = {
            [
                (big, NSRect(x: 0, y: 0, width: 2560, height: 1410)),
                (small, NSRect(x: 2560, y: 190, width: 1728, height: 1084)),
            ]
        }
        bar.steady.frames = {
            asked += 1
            return place
        }
        bar.openSettings = {}
        func never(_ seconds: Double = 0.4) -> Bool { !wait(seconds) { bar.isOpen } }
        func isUnder(_ icon: NSRect) -> Bool {
            bar.isOpen && bar.icon == icon
                && bar.frame.map { abs($0.minX - icon.minX) < 3 && abs($0.maxY - icon.minY) < 3 } == true
        }
        // what we hear of every click
        func click(_ at: NSPoint) {
            mouse = at
            bar.clicked()
        }
        // and what our icon tells by itself
        func press(_ at: NSPoint) {
            click(at)
            bar.steady.pressed()
        }
        func away() {
            click(NSPoint(x: 900, y: 700))
            world = world.filter { $0.layer != 101 }
        }

        // Petit Mac's own icon, with our switch off.
        bar.watch(true)
        click(NSPoint(x: 1500, y: 1425))
        check(never(1.8) && told.isEmpty && asked == 0, "a click in the menu bar is no click on an icon we know")
        let menu = one(40001, petitMac, 101, 1997, 1240, 276, 168)
        let menuRight = one(40002, petitMac, 101, 3727, 1104, 276, 168)
        click(NSPoint(x: 2010, y: 1425))
        world.insert(menu, at: 0)
        check(
            wait(1) { bar.isOpen }
                && bar.frame.map { $0.contains(menu.frame) && $0.maxY <= menu.frame.maxY + 2 } == true,
            "when Petit Mac's menu opens under it, the panel covers that")
        check(bar.icon == NSRect(x: 1996, y: 1410, width: 32, height: 30), "and the lid lies over its icon")
        world = onBig
        check(wait(1) { !bar.isOpen }, "when that menu closes, the panel does too")
        world = onSmall
        click(NSPoint(x: 3745, y: 1290))
        world.insert(menuRight, at: 0)
        check(wait(1) { bar.frame?.contains(menuRight.frame) == true }, "it works on the other display as well")
        away()
        world = onBig
        let pushed = one(40003, petitMac, 101, 2276, 1240, 276, 168)
        click(NSPoint(x: 2530, y: 1425))
        world.insert(pushed, at: 0)
        check(
            wait(1) { bar.frame?.contains(pushed.frame) == true } && bar.icon == nil,
            "near the edge of the display the menu is pushed aside, and nothing lies over the wrong icon")
        away()
        click(NSPoint(x: 300, y: 1425))
        world.insert(one(40010, petitMac, 101, 280, 1150, 250, 258), at: 0)
        check(never(), "Petit Mac's menus in the menu bar are left alone")
        away()
        click(NSPoint(x: 1500, y: 1425))
        world.insert(menu, at: 0)
        check(never(), "so is one that belongs to no click")
        away()
        mouse = NSPoint(x: 2010, y: 1425)
        bar.clicked(.option)
        world.insert(menu, at: 0)
        check(never(), "with Option held down you get Petit Mac's own menu")
        away()
        bar.watch(false)

        func lidIsRight() -> Bool { bar.lidFrame == (bar.isOpen ? bar.icon : nil) }
        bar.watch(true)
        click(NSPoint(x: 2200, y: 1425))
        world.insert(menu, at: 0)
        check(never(), "a click beside that icon, but above its menu, is another one")
        away()
        click(NSPoint(x: 1960, y: 1425))
        world.insert(menu, at: 0)
        check(never(), "on the left side, too")
        away()
        click(NSPoint(x: 2010, y: 1425))
        world.insert(one(40012, petitMac, 101, 1997, 900, 276, 168), at: 0)
        check(never(), "a menu that hangs lower is another one")
        away()
        world.insert(menu, at: 0)
        click(NSPoint(x: 2010, y: 1425))
        check(never(0.25), "a click that closes its menu opens nothing")
        world = onBig
        check(never(0.6), "also not when the menu has gone")
        world.insert(menu, at: 0)
        click(NSPoint(x: 2010, y: 1425))
        check(
            never(0.25) && wait(1) { bar.isOpen }, "but one that is still there after a while was opened by this click")
        away()
        bar.watch(false)
        let box = one(70, 9002, 25, 1900, 1380, 300, 60)
        check(
            Windows([box] + onBig).with(ours, displays: displays).all.first == box,
            "a smaller window in the layer of the icons is no menu bar")

        // Our own icon.
        // AppKit knows one place, on the display you are working on
        told = []
        place = [ours[0]]
        bar.watch(true)
        bar.showOurs(true)
        check(
            !wait(1) { !told.isEmpty }
                && wait(2) { told.count == 1 && told[0].hasPrefix("Our own icon is in the menu bar, says AppKit: ") },
            "switched on, our icon is found, once its place no longer changes")
        click(middle(ours[0]))
        check(never(), "a click on it that we only hear of does nothing yet")
        bar.steady.pressed()
        check(isUnder(ours[0]) && bar.model.page == .main, "our icon itself opens the panel, right under it")
        bar.clicked()
        check(isUnder(ours[0]), "when we hear of that click only afterwards, it stays")
        bar.steady.pressed()
        check(!bar.isOpen, "the second click closes it")
        check(bar.lidFrame == nil, "and the lid is gone with it: nothing swallows clicks any more")
        press(middle(ours[0]))
        check(lidIsRight(), "the lid lies exactly over that icon")
        press(middle(ours[0]))
        world = onSmall
        place = [ours[1]]
        press(middle(ours[1]))
        check(isUnder(ours[1]) && !wait(0.6) { !isUnder(ours[1]) }, "a click on the other display moves it there")
        click(NSPoint(x: 3000, y: 1290))
        check(!bar.isOpen, "one somewhere else in the menu bar closes it")
        world = onBig
        place = [ours[0]]
        press(NSPoint(x: ours[0].maxX + 12, y: 1425))
        check(isUnder(ours[0]), "you may have moved the pointer a little since the click")
        away()
        press(middle(ours[0]))
        place = [ours[0].offsetBy(dx: 32, dy: 0)]
        check(wait(1) { isUnder(place[0]) }, "when another icon goes and ours moves along, the panel follows")
        away()
        place = [ours[0]]
        button = 0
        bar.watch(false)
        bar.watch(true)
        told = []
        click(middle(ours[0]))
        check(
            never(0.8) && told == ["Our own icon was clicked, but macOS did not tell it"],
            "a click that our icon doesn't tell opens nothing, for another app's icon can lie there by now")
        button = 1
        bar.open(.news)
        check(isUnder(ours[0]) && bar.model.page == .news, "news opens under our icon")
        press(middle(ours[0]))
        check(isUnder(ours[0]) && bar.model.page == .main, "a click on it then shows everything")
        away()
        world = [covering, one(51, server, 24, 2560, 1274, 1728, 33)] + mac
        bar.open(.main)
        check(
            bar.icon == nil && bar.lidFrame == nil && bar.frame?.maxY == 1406,
            "while the game covers the menu bar you are working on, the panel opens in the corner")
        bar.close()
        world = [covering, one(60001, 9002, 26, 2560, 190, 1728, 1117)] + mac
        bar.open(.main)
        check(bar.icon == nil && bar.frame?.maxY == 1406, "without any menu bar it opens in the corner")
        bar.close()
        world = onBig

        // AppKit knows less, or something else.
        bar.watch(false)
        bar.watch(true)
        told = []
        world = onSmall
        press(NSPoint(x: 3711, y: 1290))
        check(
            isUnder(NSRect(x: 3694, y: 1274, width: 34, height: 33))
                && !wait(0.8) { !bar.isOpen || bar.icon?.minX != 3694 },
            "without a place on this display the panel hangs where you clicked, and stays there")
        check(
            told.first == "Our own icon was clicked at 3711,1290, but AppKit doesn't know it there",
            "the log says so: \(told)")
        bar.pressedLid()
        check(!bar.isOpen, "a second click on it closes the panel")
        world = onBig
        press(NSPoint(x: 1700, y: 1425))
        check(
            isUnder(NSRect(x: 1683, y: 1410, width: 34, height: 30)) && !wait(0.8) { bar.icon?.minX != 1683 },
            "with a wrong place too: the pointer knows better")
        away()
        check(
            SteadyIcon.places([NSRect(x: 900, y: 700, width: 34, height: 30), ours[1], ours[0]], on: displays) == ours,
            "only a window in a menu bar is a place of our icon")
        check(
            SteadyIcon.places(
                [ours[0].offsetBy(dx: 0, dy: 30), NSRect(x: 2560, y: 1274, width: 1, height: 33)], on: displays
            ).isEmpty, "none that has slid away, and none without width")
        mouse = middle(ours[0])
        bar.steady.press(.command)
        check(!bar.isOpen, "with Command held down our icon is moved, and nothing opens")
        bar.steady.press(.option)
        check(isUnder(ours[0]), "with Option it opens like without")
        away()
        press(NSPoint(x: ours[0].midX + 45, y: 1425))
        check(isUnder(ours[0]), "45 points beside the place it is still the same icon")
        away()
        press(NSPoint(x: ours[0].midX - 70, y: 1425))
        check(bar.icon?.midX == ours[0].midX - 70, "70 points beside the place is another place")
        away()
        press(middle(ours[0]))
        place = [ours[0].offsetBy(dx: 32, dy: 0)]
        check(wait(1) { isUnder(place[0]) }, "after a click in the right place the panel follows the icon again")
        away()
        place = [ours[0]]
        mouse = NSPoint(x: 900, y: 700)
        bar.steady.pressed()
        check(isUnder(ours[0]), "pressed without the pointer, for example with VoiceOver, it opens under the icon")
        away()
        world = onSmall
        place = [ours[1]]
        press(middle(ours[1]))
        let both = bar.displays
        bar.displays = { [both()[0]] }
        world = onBig
        place = [ours[0]]
        // reaches only this program
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        check(
            wait(1) { isUnder(ours[0]) },
            "when the display with the panel is closed, the panel moves to the icon on the other one")
        away()
        bar.displays = both
        bar.showOurs(false)
        place = []
        told = []
        bar.showOurs(true)
        bar.explainOurs(true)
        check(
            bar.model.page == .icon(.new) && wait(4) { bar.model.page == .icon(.missing) } && told.count == 1
                && told[0].hasPrefix("Our own icon is not to be seen in the menu bar."),
            "without any place you are not told to hide Petit Mac's icon")
        place = [ours[0]]
        check(wait(3) { bar.model.page == .icon(.new) }, "until AppKit knows the place")
        bar.showOurs(false)
        place = []
        bar.showOurs(true)
        bar.explainOurs(true)
        _ = wait(4) { bar.model.page == .icon(.missing) }
        // one look was still on its way
        bar.leave()
        _ = wait(0.4) { false }
        let before = asked
        _ = wait(0.7) { false }
        check(asked == before, "and nobody keeps asking")
        press(NSPoint(x: 1981, y: 1425))
        check(isUnder(NSRect(x: 1964, y: 1410, width: 34, height: 30)), "the click still opens it in the right place")
        away()
        place = [ours[0]]
        press(middle(ours[0]))
        let wasThere = bar.lidFrame
        bar.showOurs(false)
        bar.explainOurs(false)
        _ = wait(0.5) { false }
        check(
            bar.isOpen && wasThere == ours[0] && bar.lidFrame == nil,
            "with our icon switched off nothing lies over its old place")
        bar.leave()
        // The display you are not working on. Its menu bar is a picture: a click makes it the active one, and a moment
        // later AppKit knows the place there.
        bar.showOurs(true)
        bar.watch(false)
        bar.watch(true)
        told = []
        button = 0
        world = onBig
        place = [ours[0]]
        click(middle(ours[1]))
        world = onSmall
        place = [ours[1]]
        check(
            wait(1) { isUnder(ours[1]) }
                && told.contains { $0.contains("although the click only made this display the active one") },
            "one click on our icon is enough on the display you are not working on")
        bar.steady.pressed()
        check(isUnder(ours[1]), "when our icon tells of that click after all, the panel stays")
        away()
        world = onBig
        place = [ours[0]]
        click(NSPoint(x: 3600, y: 1290))
        world = onSmall
        place = [ours[1]]
        check(never(1.8), "a click on another icon there opens nothing")
        world = [one(60002, 9002, 0, 0, 0, 2560, 1440)] + onSmall
        click(middle(ours[0]))
        world = onBig
        place = [ours[0]]
        check(never(1.8), "neither does one in a full screen app, although the menu bar comes down over it afterwards")
        world = onBig
        place = []
        press(NSPoint(x: 1970, y: 1425))
        check(
            bar.isOpen && bar.lidFrame == nil,
            "where AppKit doesn't know our icon nothing lies over the menu bar, for another app's icon could be there")
        press(NSPoint(x: 1992, y: 1425))
        check(!bar.isOpen && never(0.3), "a second click at the other end of our icon closes the panel all the same")
        press(NSPoint(x: 1970, y: 1425))
        place = [ours[0]]
        press(NSPoint(x: 1992, y: 1425))
        check(!bar.isOpen && never(0.3), "also when AppKit knows the place by then")
        press(middle(ours[0]))
        check(isUnder(ours[0]) && bar.lidFrame == ours[0], "and the next one opens it again")
        away()
        place = []
        press(NSPoint(x: 1970, y: 1425))
        away()
        place = [ours[0]]
        bar.open(.news)
        place = [ours[0].offsetBy(dx: 32, dy: 0)]
        check(
            wait(1) { isUnder(place[0]) && bar.lidFrame == place[0] },
            "news follows our icon, whatever the click before it was")
        let here = place
        place = [ours[1]]
        world = onSmall
        check(
            wait(1) { bar.lidFrame == nil } && bar.isOpen,
            "while you work on the other display, nothing lies over the icons here, although the news stays")
        place = here
        world = onBig
        check(wait(1) { bar.lidFrame == here[0] }, "until AppKit knows the place again")
        bar.leave()
        bar.showOurs(false)
        bar.watch(false)
        check(
            NSApp.windows.compactMap { $0 as? PanelWindow }.allSatisfy { !$0.canBecomeKey && !$0.isKeyWindow },
            "no panel of these tests can take the keyboard away from you")
    }

    /// The background part shows our icon, as long as Petit Mac's would be there.
    func steadyIconComes() throws {
        let p = try home("steady-comes")
        let before = Log.file
        try makeFolder(p.support)
        try Data().write(to: URL(fileURLWithPath: p.loginItem))
        Log.file = p.log
        defer { Log.file = before }
        // reaches only this program
        func tell(_ name: Notification.Name) {
            NSWorkspace.shared.notificationCenter.post(
                name: name, object: NSWorkspace.shared, userInfo: [NSWorkspace.applicationUserInfoKey: Pretend()])
        }
        func petitMac(_ isOpen: Bool) {
            if isOpen {
                files.createFile(atPath: p.home + "/petit-mac-is-open", contents: nil)
            } else {
                unlink(p.home + "/petit-mac-is-open")
            }
            tell(
                isOpen ? NSWorkspace.didLaunchApplicationNotification : NSWorkspace.didTerminateApplicationNotification)
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let agent = Agent(p, package, unseen: 1000)
        agent.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        guard let menu = agent.menu else {
            check(false, "it has a panel")
            return
        }
        let ours = Windows.One(number: 2, owner: 700, layer: 25, frame: NSRect(x: 1964, y: 1410, width: 32, height: 30))
        var pages = 0
        menu.isOneWindow = false
        menu.look = { _ in Windows(menu.steady.isShown ? [ours] : []) }
        menu.petitMac = { [85118] }
        menu.isGame = { _ in false }
        menu.pointer = { NSPoint(x: 1980, y: 1425) }
        menu.displays = {
            [(NSRect(x: 0, y: 0, width: 2560, height: 1440), NSRect(x: 0, y: 0, width: 2560, height: 1410))]
        }
        menu.steady.frames = { [ours.frame] }
        menu.openSettings = { pages += 1 }
        menu.buttons = { 1 }

        petitMac(true)
        check(!wait(1.2) { menu.steady.isShown }, "without the switch there is no icon of ours")
        menu.open(.main)
        menu.model.set(.icon, on: true)
        check(
            menu.steady.isShown && menu.model.page == .icon(.new) && pages == 1 && names(p.support).contains("on-icon"),
            "the switch brings it at once")
        func news(_ version: String) throws {  // a version with which other players have trouble is installed
            try answer(version).write(to: URL(fileURLWithPath: p.home + "/stand-in-service"))
            try reports([version, version]).write(to: URL(fileURLWithPath: p.home + "/stand-in-issues"))
            try playedVersion(p, version)
        }
        files.createFile(atPath: p.home + "/petit-mac-is-in-front", contents: nil)
        try news("1.1.0")
        tell(NSWorkspace.didActivateApplicationNotification)
        check(
            wait(5) { !Report(p).unread.isEmpty } && !wait(1) { menu.model.page != .icon(.new) },
            "news that comes meanwhile does not take those words away")
        menu.model.owner?.close()
        check(wait(2) { menu.isOpen && menu.model.page == .news }, "it comes as soon as you have read them")
        Newsroom.markRead(Report(p).unread, p)
        unlink(p.home + "/petit-mac-is-in-front")
        menu.leave()
        petitMac(false)
        check(wait(3) { !menu.steady.isShown }, "it goes with Petit Mac")
        petitMac(true)
        check(wait(3) { menu.steady.isShown } && !menu.isOpen && pages == 1, "and comes with it, without another word")
        var game = try pretendGame(p)
        petitMac(false)
        check(!wait(1.5) { !menu.steady.isShown }, "while the game runs it stays, also without Petit Mac")
        check(menu.isListening, "and we still hear of the clicks on it, should macOS keep one to itself")
        menu.clicked()
        menu.steady.pressed()
        check(menu.isOpen && menu.icon == ours.frame, "and a click on it opens the panel")
        menu.leave()
        end(game)
        check(wait(4) { !menu.steady.isShown } && !menu.isListening, "after the game it goes, and we listen no longer")
        petitMac(true)
        _ = wait(3) { menu.steady.isShown }

        tool("/bin/rm", [p.support + "/on-icon"])  // by hand, or by another copy of the app
        check(
            wait(4) { !menu.steady.isShown } && !wait(1) { menu.isOpen },
            "turned off from outside, it goes as well, and nothing opens by itself")
        tool("/usr/bin/touch", [p.support + "/on-icon"])
        check(
            wait(4) { menu.steady.isShown } && !wait(1) { menu.isOpen } && pages == 1, "the same when it is turned on")
        menu.open(.main)
        menu.model.set(.icon, on: false)
        menu.model.set(.icon, on: true)
        check(menu.model.page == .icon(.new) && pages == 2, "your own click brings those words again")
        game = try pretendGame(p)
        petitMac(true)
        check(wait(8) { !menu.isOpen } && menu.steady.isShown, "that page is not in the way when the game starts")
        end(game)
        _ = wait(3) { Playing(p).isIdle }
        petitMac(true)
        _ = wait(1.5) { false }

        // here macOS keeps the place of our icon
        let note = p.home + "/Library/Preferences/\(Bundle.main.bundleIdentifier ?? "").plist"
        try makeFolder(p.home + "/Library/Preferences")
        menu.steady.kept = ({ 548.0 }, { [files] _ in files.createFile(atPath: note, contents: nil) })
        menu.open(.main)
        menu.model.remove()
        check(
            wait(15) {
                if case .gone(let words) = menu.model.page { words.hasSuffix(IconHint.farewell) } else { false }
            }, "the last words remind you of Petit Mac's own icon")
        check(
            wait(2) { !menu.steady.isShown } && menu.isOpen && !files.fileExists(atPath: p.support),
            "and ours is gone by then")
        check(!wait(0.5) { files.fileExists(atPath: note) }, "and what macOS noted about it, too")

        // The app is thrown away: a real background part of its own, whose panel nobody sees.
        for wasOn in [true, false] {
            let q = try home(wasOn ? "steady-trash" : "plain-trash")
            let app = Package(path: q.home + "/Applications/" + Package.name)
            try install(q)
            try Background(q).stop()
            if wasOn { try q.set(.icon, on: true) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2.5) { _ = Setup(q).trash(app) }
            let said = PetitBoost.run(app.background, ["--agent", "--unseen", "9", "--home", q.home], limit: 30).output
            check(
                isOriginal(q) && !files.fileExists(atPath: q.support) && !files.fileExists(atPath: q.log)
                    && said.contains("page gone(\"Petit Boost is removed. ") == wasOn,
                wasOn
                    ? "thrown away with its icon in use, it removes everything and says that Petit Mac's can be hidden"
                    : "without, it goes without a word")
        }
        check(
            Model.Page.gone("").comesByItself && Model.Page.news.comesByItself && !Model.Page.main.comesByItself
                && !Model.Page.icon(.new).comesByItself, "what opens without your click leaves the keyboard alone")
        let r = try home("steady-remove")
        try install(r)
        try r.set(.icon, on: true)
        var last: [String] = []
        var setup = Setup(r)
        setup.tell = { last.append($0) }
        try setup.remove()
        check(last.last == IconHint.farewell, "so does --remove")
    }
}
