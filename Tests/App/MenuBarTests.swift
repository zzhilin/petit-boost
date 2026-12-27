import AppKit

/// The panel that opens with Petit Mac's icon in the menu bar.
extension SelfTest {
    /// The numbers, places and widths are those of a real Mac with two displays. `macOS` swaps the two rows as macOS
    /// does.
    func otherDisplay() throws {
        let p = try home("other-display")
        let big = NSRect(x: 0, y: 0, width: 2560, height: 1440)
        let small = NSRect(x: 2560, y: 190, width: 1728, height: 1117)
        let displays = [big, small]
        let petitMac: pid_t = 85118
        let center: pid_t = 700
        func one(_ number: Int, _ owner: pid_t, _ layer: Int, _ x: Double, _ y: Double, _ w: Double, _ h: Double)
            -> Windows.One
        {
            Windows.One(number: number, owner: owner, layer: layer, frame: NSRect(x: x, y: y, width: w, height: h))
        }
        // from the right end; the last ones are Petit Mac's
        let own = [13, 15, 99, 12, 14, 57, 88, 89, 90, 15788, 28789]
        let copied = [28629, 28644, 28653, 28620, 28637, 28645, 28649, 28651, 28652, 28654, 28790]
        let widths: [Double] = [146, 42, 32, 42, 38, 44, 41, 41, 68, 38, 31]
        func row(_ numbers: [Int], end: Double, y: Double, height: Double, _ widths: [Double]) -> [Windows.One] {
            var x = end
            return zip(numbers, widths).map { number, width in
                x -= width
                return one(number, center, 25, x, y, width, height)
            }
        }
        func onBig(_ numbers: [Int], _ widths: [Double]) -> [Windows.One] {
            row(numbers, end: 2560, y: 1410, height: 30, widths)
        }
        // its menu bar is not to be seen: a full screen app is there
        func onSmall(_ numbers: [Int], _ widths: [Double]) -> [Windows.One] {
            row(numbers, end: 4290, y: 1274, height: 33, widths)
        }
        // the last one: another app's window on the layer of the icons
        let program = [
            one(28786, petitMac, 0, 600, 300, 1100, 700), one(28780, petitMac, 0, 0, 0, 1, 1),
            one(60, 555, 25, 3455, 923, 391, 216),
        ]
        let mineActive = onBig(own, widths)
        let otherActive = onBig(copied, widths)

        let twins: Set<Int> = [28789, 28790]
        check(
            Windows(mineActive + onSmall(copied, widths) + program).copies(of: [28789], displays: displays) == twins
                && Windows(otherActive + onSmall(own, widths) + program).copies(of: [28789], displays: displays)
                    == twins,
            "Petit Mac's icon and its copy belong together, whichever display is the active one")
        check(
            Windows(mineActive + onSmall(copied, widths)).copies(of: [57], displays: displays) == [57, 28645],
            "so do all others")
        var other = widths
        other[4] = 45
        check(
            Windows(mineActive + onSmall(copied, other)).copies(of: [28789], displays: displays) == [28789],
            "while the two rows differ, nothing is taken for the copy")
        check(
            Windows(mineActive + onSmall(Array(copied.prefix(7)), widths)).copies(of: [28789], displays: displays) == [
                28789
            ], "nor when the other display has no room for it")
        check(
            Windows(mineActive).copies(of: [28789], displays: [big]) == [28789]
                && Windows([]).copies(of: [28789], displays: []) == [28789], "with one display there is none")
        // macOS has just added an icon here, but not yet on the other display
        let more = onBig(Array(own.prefix(10)) + [50001, 28789], Array(widths.prefix(10)) + [31, 31])
        check(
            Windows(more + onSmall(copied, widths)).copies(of: twins, displays: displays) == twins,
            "when both are known, a new icon beside them is not taken for one of them")

        NSApplication.shared.setActivationPolicy(.prohibited)
        let bar = MenuBar(Model(p), unseen: true)
        var isBigActive = false
        var isDesktop = false
        var isUp = false
        var renamed: [Int: Int] = [:]
        var menu: [Windows.One] = []
        var told: [String] = []
        var mouse = NSPoint.zero
        var running: Set<pid_t> = [petitMac]
        func world(_ hidden: Bool) -> [Windows.One] {
            let row = isBigActive ? mineActive : otherActive
            let all =
                menu
                + (!isUp
                    ? row
                    : hidden
                        ? row.map {
                            var one = $0
                            one.frame.origin.y += 20
                            return one
                        } : []) + (hidden || isDesktop ? onSmall(isBigActive ? copied : own, widths) : []) + program
            return all.map { one in
                var one = one
                one.number = renamed[one.number] ?? one.number
                return one
            }
        }
        bar.isOneWindow = false
        bar.look = { Windows(world($0)) }
        bar.pointer = { mouse }
        bar.petitMac = { running }
        bar.isGame = { _ in false }
        bar.say = { told.append($0) }
        bar.displays = {
            [
                (big, NSRect(x: 0, y: 0, width: 2560, height: 1410)),
                (small, NSRect(x: 2560, y: 190, width: 1728, height: 1084)),
            ]
        }
        let its = mineActive.last!
        let itsMenu = one(40001, petitMac, 101, its.frame.minX + 1, 1240, 276, 168)
        let place = NSPoint(x: its.frame.midX, y: 1425)
        let elsewhere = NSPoint(x: 900, y: 700)
        // what it does with a click on a copy: the display becomes the active one, which it calls another Space, and
        // nothing else happens
        func macOS() {
            _ = wait(0.1) { false }
            isBigActive = true
            // reaches only this program
            NSWorkspace.shared.notificationCenter.post(
                name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
        }
        func isThere() -> Bool {
            bar.isOpen && bar.icon == its.frame
                && bar.frame.map { $0.contains(itsMenu.frame) && $0.maxY <= itsMenu.frame.maxY + 2 } == true
                && bar.model.page == .main
        }
        func away() {
            mouse = elsewhere
            bar.clicked()
            menu = []
            _ = wait(0.3) { false }
        }
        // Petit Mac was opened anew
        func again() {
            away()
            running = []
            bar.watch(false)
            bar.watch(true)
            running = [petitMac]
            told = []
        }

        // The very first click after Petit Mac was opened.
        bar.watch(true)
        mouse = place
        bar.clicked()
        check(!bar.isOpen, "a first click on the copy: at first nobody knows whether a menu comes")
        macOS()
        check(wait(1) { isThere() }, "none comes, so the panel opens where it would be")
        bar.pressedLid()
        check(isThere(), "somebody who has clicked again by then does not close it")
        check(
            told == [
                "The panel opened without Petit Mac's menu, because the click only made this display the active one"
            ], "and the log says why: \(told)")
        _ = wait(1.8) { false }
        check(isThere(), "it stays")
        bar.pressedLid()
        check(!bar.isOpen, "until you click the icon again")
        again()
        isBigActive = false
        mouse = place
        bar.clicked()
        macOS()
        _ = wait(1) { isThere() }
        away()
        check(!bar.isOpen, "or somewhere else")
        again()
        isBigActive = false
        mouse = NSPoint(x: otherActive[9].frame.midX, y: 1425)
        bar.clicked()
        macOS()
        check(!wait(1.8) { bar.isOpen }, "a click on another app's copy opens nothing")
        again()
        isBigActive = false
        mouse = place
        bar.clicked()
        check(
            !wait(1.8) { bar.isOpen }
                && told == ["A click on what looked like Petit Mac's icon, but its menu did not come"],
            "nor does one that changes nothing at all")
        again()
        isBigActive = true
        mouse = place
        bar.clicked()
        check(!wait(1.8) { bar.isOpen }, "nor one on the active display when no menu comes")

        // Once its menu has opened, the icon and its copy are known.
        again()
        isBigActive = true
        mouse = place
        bar.clicked()
        menu = [itsMenu]
        check(wait(1) { isThere() }, "on the active display the panel opens with Petit Mac's menu as ever")
        away()
        isBigActive = false
        mouse = place
        told = []
        bar.clicked()
        check(isThere(), "from then on a click on the copy opens the panel at once")
        bar.pressedLid()
        check(!bar.isOpen, "and a second one closes it at once, too")
        bar.clicked()
        macOS()
        check(isThere(), "the change of the active display does not close it")
        _ = wait(1.8) { false }
        check(isThere() && told.count == 3, "nor does the menu that never comes: \(told)")
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
        check(!bar.isOpen, "but changing the Space later does")
        away()
        isBigActive = false
        mouse = place
        bar.clicked()
        bar.leave()
        macOS()
        check(!wait(1.8) { bar.isOpen }, "closed again at once, it does not come back")
        away()
        isBigActive = false
        mouse = place
        bar.clicked(.option)
        macOS()
        check(!wait(1) { bar.isOpen }, "with Option held down it is left to Petit Mac")
        away()
        isBigActive = false
        bar.open(.news)
        check(bar.icon == its.frame, "news finds the copy as well")
        bar.close()
        // Another icon was made together with Petit Mac's, so there is no guess.
        again()
        renamed = [15788: 28791, 28654: 28792]
        isBigActive = false
        mouse = place
        bar.clicked()
        macOS()
        check(!wait(1.8) { bar.isOpen }, "with two candidates a first click on the copy opens nothing")
        bar.clicked()
        menu = [itsMenu]
        check(wait(1) { isThere() }, "the second one opens Petit Mac's menu, and the panel with it")
        away()
        isBigActive = false
        mouse = place
        bar.clicked()
        check(isThere(), "then the copy is found by its place in the row, and one click is enough")
        macOS()
        _ = wait(0.5) { false }
        away()
        renamed = [:]
        // With our own icon there, Petit Mac's can be hidden, and then the guess may be somebody else's icon.
        again()
        isBigActive = false
        bar.steady.frames = { [] }
        bar.showOurs(true)
        mouse = place
        bar.clicked()
        macOS()
        check(!wait(1.8) { bar.isOpen }, "with our own icon there, a mere guess is not enough")
        bar.showOurs(false)

        // Without a full screen app the other display shows its menu bar, too. Then the clicked copy does not vanish:
        // it changes places with the icon.
        again()
        isDesktop = true
        isBigActive = false
        mouse = place
        bar.clicked()
        macOS()
        check(
            wait(1) { isThere() },
            "while both menu bars are to be seen, a first click on the copy opens the panel as well")
        again()
        isBigActive = true
        mouse = place
        bar.clicked()
        menu = [itsMenu]
        _ = wait(1) { isThere() }
        away()
        isBigActive = false
        mouse = place
        told = []
        bar.clicked()
        try p.set(.timer, on: false)
        macOS()
        check(
            wait(1) { told.count == 2 } && isThere(),
            "a known one opens it at once, and then the panel takes the keyboard: \(told)")
        check(
            bar.model.report.on[.timer] == false,
            "it looks again then, because another app has come to the front, maybe instead of the game")
        try p.set(.timer, on: true)
        away()
        let there = onSmall(own, widths).last!
        isBigActive = false
        mouse = NSPoint(x: there.frame.midX, y: 1290)
        bar.clicked()
        menu = [one(40002, petitMac, 101, there.frame.minX + 1, 1104, 276, 168)]
        _ = wait(0.3) { false }
        check(bar.isOpen && bar.icon == there.frame, "the panel is open over Petit Mac's menu on the other display")
        mouse = place
        bar.clicked()
        menu = []
        macOS()
        check(wait(1) { isThere() }, "a click on the icon here brings it here")
        again()
        isDesktop = false
        isBigActive = false
        mouse = place
        bar.clicked()
        isUp = true
        macOS()
        check(
            wait(1) { isThere() },
            "nor does it matter that the menu bar of a full screen has gone again, because the pointer has moved on")
        isUp = false
        again()
        isBigActive = false
        mouse = place
        bar.clicked()
        mouse = elsewhere
        bar.clicked()
        macOS()
        check(!wait(0.8) { bar.isOpen }, "after a click on the copy and one somewhere else nothing opens any more")
        // What was drawn for the first click is forgotten with the second one, or the panel would show how things were.
        for (how, second) in [
            ("on it again", { bar.clicked() }),
            (
                "somewhere else",
                {
                    mouse = elsewhere
                    bar.clicked()
                }
            ), ("with Option held down", { bar.clicked(.option) }),
            (
                "on our own icon",
                {
                    mouse = NSPoint(x: mineActive[9].frame.midX, y: 1425)
                    bar.clicked()
                }
            ),
        ] as [(String, () -> Void)] {
            again()
            isBigActive = false
            bar.steady.frames = { [mineActive[9].frame] }
            mouse = place
            bar.clicked()
            bar.showOurs(how == "on our own icon")
            try p.set(.timer, on: false)
            second()
            bar.open(.main)
            check(
                bar.model.report.on[.timer] == false,
                "after a click on the copy and one \(how) the panel shows how things are now")
            try p.set(.timer, on: true)
        }
        away()
        bar.showOurs(false)
        // The other display was plugged in later.
        again()
        renamed = [28790: 50790]
        isBigActive = false
        mouse = place
        bar.clicked()
        macOS()
        check(wait(1) { isThere() }, "a copy that was made much later than the icon is found by its place")
        // Petit Mac's icon was made late, and only another app's is where it is looked for.
        again()
        renamed = [28789: 50789, 28790: 50790, 15788: 28791, 28654: 28792]
        isBigActive = true
        mouse = place
        bar.clicked()
        menu = [itsMenu]
        _ = wait(1) { isThere() }
        away()
        isBigActive = false
        mouse = place
        bar.clicked()
        check(isThere(), "a wrong guess is forgotten as soon as Petit Mac's menu has opened")
        again()
        isBigActive = true
        mouse = NSPoint(x: mineActive[9].frame.midX, y: 1425)
        bar.clicked()
        _ = wait(1.7) { false }
        isBigActive = false
        bar.clicked()
        macOS()
        check(
            !wait(0.8) { bar.isOpen },
            "and when a click has shown that it is wrong, that icon's copy opens nothing either")
        bar.watch(false)
    }

    /// Nobody clicks here: the test says where the pointer is and which windows there are. The numbers are those of a
    /// real evening.
    func oneIcon() throws {
        let p = try home("icon")
        // two displays
        let big = NSRect(x: 0, y: 0, width: 2560, height: 1440)
        let small = NSRect(x: 2560, y: 190, width: 1728, height: 1117)
        func one(
            _ number: Int, _ owner: pid_t, _ layer: Int, _ x: Double, _ y: Double, _ w: Double, _ h: Double,
            alpha: Double = 1
        ) -> Windows.One {
            Windows.One(
                number: number, owner: owner, layer: layer, frame: NSRect(x: x, y: y, width: w, height: h), alpha: alpha
            )
        }
        let petitMac: pid_t = 85118
        let center: pid_t = 700
        let game: pid_t = 9001
        let left = one(28789, center, 25, 1996, 1410, 32, 30)
        let right = one(28790, center, 25, 3726, 1274, 32, 33)
        let others = [
            one(310, center, 25, 1958, 1410, 38, 30), one(311, center, 25, 3688, 1274, 38, 33),
            one(29500, center, 25, 2100, 1410, 40, 30), one(29501, center, 25, 3830, 1274, 40, 33),
            one(50, 400, 24, 0, 1410, 2560, 30), one(51, 400, 24, 2560, 1274, 1728, 33),
            one(28786, petitMac, 0, 600, 300, 1100, 700),
        ]
        let own = one(28780, petitMac, 0, 0, 0, 1, 1)
        let all = [left, right] + others + [own]
        let menu = one(40001, petitMac, 101, 1997, 1240, 276, 168)
        let menuRight = one(40002, petitMac, 101, 3727, 1104, 276, 168)

        let displays = [big, small]
        check(
            Windows(all).probableIcons(of: [petitMac], displays: displays) == [28789, 28790],
            "Petit Mac's icon is found on both displays")
        check(
            Windows(all + [one(28795, center, 25, 1900, 1410, 32, 30)]).probableIcons(
                of: [petitMac], displays: displays) == [28790],
            "with two candidates on a display it rather does not guess")
        check(
            Windows([left, right] + others.dropLast()).probableIcons(of: [petitMac], displays: displays).isEmpty
                && Windows(all).probableIcons(of: [], displays: displays).isEmpty, "nor without any window of Petit Mac"
        )
        check(
            Windows(all).menu(of: [petitMac]) == nil && Windows([menu] + all).menu(of: [petitMac]) == menu.frame,
            "its menu is told from its other windows")

        NSApplication.shared.setActivationPolicy(.prohibited)
        let bar = MenuBar(Model(p), unseen: true)
        var world = all
        var mouse = NSPoint(x: 2010, y: 1425)
        var closed = 0
        var opened = 0
        bar.isOneWindow = false
        bar.look = { _ in Windows(world) }
        bar.pointer = { mouse }
        bar.petitMac = { [petitMac] }
        bar.isGame = { $0 == game }
        bar.displays = {
            [
                (big, NSRect(x: 0, y: 0, width: 2560, height: 1410)),
                (small, NSRect(x: 2560, y: 190, width: 1728, height: 1084)),
            ]
        }
        bar.closed = { closed += 1 }
        bar.opened = { opened += 1 }
        var told: [String] = []
        bar.say = { told.append($0) }
        func covers(_ menu: Windows.One) -> Bool {
            bar.frame.map { $0.contains(menu.frame) && $0.maxY <= menu.frame.maxY + 2 } == true
        }
        func never(_ seconds: Double = 0.4) -> Bool { !wait(seconds) { bar.isOpen } }

        bar.clicked()
        check(never(), "while Petit Mac is closed, a click there means nothing")
        bar.watch(true)
        bar.clicked()
        check(!bar.isOpen, "the first click waits for Petit Mac's menu")
        world = [menu] + all
        check(wait(1) { bar.isOpen } && covers(menu) && wait(1) { opened == 1 }, "and the panel covers it")
        check(
            told.count == 1 && told[0].hasPrefix("The panel opened over Petit Mac's menu, "),
            "the log says what became of the first click: \(told)")
        world = all
        check(wait(1) { !bar.isOpen } && closed == 1, "when that menu closes, for example with Esc, the panel does too")
        bar.clicked()
        check(bar.isOpen && covers(menu), "the next click opens the panel at once, in the same place")
        world = [menu] + all
        _ = wait(0.3) { false }
        check(bar.isOpen && covers(menu), "and it stays when Petit Mac's menu has opened under it")
        mouse = NSPoint(x: 900, y: 700)
        bar.clicked()
        check(!bar.isOpen, "a click somewhere else closes it")
        world = all
        mouse = NSPoint(x: 3740, y: 1290)
        bar.clicked()
        world = [menuRight] + all
        check(wait(1) { bar.isOpen } && covers(menuRight), "it works on the other display as well")
        check(told.count == 3 && told[1] == "The panel opened with the click on the icon", "and so do the next ones")
        told = []
        mouse = NSPoint(x: 900, y: 700)
        bar.clicked()
        world = all

        mouse = NSPoint(x: 2010, y: 1425)
        bar.clicked(.option)
        world = [menu] + all
        check(never(), "with Option held down you get Petit Mac's own menu")
        bar.clicked()
        world = all
        check(never(), "and the next click only closes that")
        _ = wait(1.3) { false }
        bar.clicked(.command)
        check(never(), "with Command an icon can be moved")
        mouse = NSPoint(x: 1970, y: 1425)
        bar.clicked()
        check(never(1.8), "other icons are left alone")
        world = [one(60000, game, 26, 0, 0, 2560, 1440)] + all
        mouse = NSPoint(x: 2010, y: 1425)
        bar.clicked()
        check(never(), "so is the game when it covers the icon")
        world = [one(60001, 400, 26, 0, 0, 2560, 1440, alpha: 0)] + all
        bar.clicked()
        check(bar.isOpen, "a window nobody can see is no obstacle")
        mouse = NSPoint(x: 100, y: 1439.5)
        bar.clicked()
        world = all

        // Near the right edge macOS moves Petit Mac's menu to the left.
        let edge = one(28789, center, 25, 2520, 1410, 32, 30)
        let pushed = one(40003, petitMac, 101, 2276, 1240, 276, 168)
        world = [edge] + all.dropFirst()
        mouse = NSPoint(x: 2530, y: 1420)
        bar.clicked()
        world = [pushed] + world
        check(
            wait(1) { covers(pushed) } && bar.frame!.maxX <= 2560, "at the edge of the display it covers that menu too")
        check(told.count == 1, "but only four of them, that is enough to see that it works")
        mouse = NSPoint(x: 900, y: 700)
        bar.clicked()
        world = all

        bar.open(.news)
        bar.clicked()
        check(
            bar.isOpen && bar.model.page == .news && covers(one(0, 0, 0, 1997, 1340, 276, 68)),
            "news opens under the icon and stays when you click somewhere else")
        mouse = NSPoint(x: 2010, y: 1425)
        bar.clicked()
        world = [menu] + all
        check(wait(1) { bar.model.page == .main } && covers(menu), "a click on the icon then shows everything")
        world = all
        _ = wait(1) { !bar.isOpen }
        world = [one(60000, game, 26, 0, 0, 2560, 1440), one(60002, 400, 26, 2560, 190, 1728, 1117)] + all
        bar.open(.main)
        check(
            bar.frame.map { $0.maxX == 2552 && $0.maxY == 1406 } == true,
            "where the icon can't be seen, it opens in the corner")
        bar.close()
        world = all
        bar.open(.news)
        bar.close()  // once more under the icon
        world =
            [one(28789, center, 25, -4000, 1410, 32, 30), one(28790, center, 25, -4000, 1274, 32, 33)] + others + [own]
        bar.open(.news)
        check(bar.frame.map { $0.maxX == 2552 && $0.maxY == 1406 } == true, "also when the icon lies off all displays")
        bar.close()
        bar.watch(false)
        world = all
        bar.open(.news)
        bar.watch(true)
        check(covers(one(0, 0, 0, 1997, 1340, 276, 68)), "news that was faster than Petit Mac's icon moves under it")
        bar.watch(false)
        check(!bar.isOpen, "when Petit Mac quits, the panel goes")
        world = all
        bar.clicked()
        check(never(), "and nothing is watched any more")

        // Clicks that come late or fast, Petit Mac's other menus, and what happens while the panel is open.
        let plain = bar.look
        var looks = 0
        bar.look = {
            looks += 1
            return plain($0)
        }
        func away() {
            mouse = NSPoint(x: 900, y: 700)
            bar.clicked()
            world = all
        }
        bar.watch(true)
        mouse = NSPoint(x: 2010, y: 1425)
        bar.clicked()
        world = [menu] + all
        _ = wait(1) { bar.isOpen }
        away()
        mouse = NSPoint(x: 3740, y: 1290)
        bar.clicked()
        check(covers(menuRight), "after the first click on one display, the panel opens at once on the other one too")
        world = [menuRight] + all
        _ = wait(0.3) { false }
        away()
        mouse = NSPoint(x: 2010, y: 1425)
        bar.clicked(.option)
        world = [menu] + all
        mouse = NSPoint(x: 2100, y: 1404)
        bar.clicked()
        check(never(0.7), "a click in Petit Mac's own menu changes nothing")
        mouse = NSPoint(x: 1970, y: 1425)
        bar.clicked()
        check(never(0.7), "nor does one on another icon, also when Petit Mac is slow to close its menu")
        mouse = NSPoint(x: 2010, y: 1425)
        bar.clicked()
        check(
            wait(1) { covers(menu) },
            "when the icon closes that menu and opens it again, or when we hear of the click late, the panel comes")
        away()

        mouse = NSPoint(x: 300, y: 1425)
        bar.clicked()
        world = [one(40010, petitMac, 101, 280, 1150, 250, 258)] + all
        check(never(), "Petit Mac's menus in the menu bar are left alone")
        bar.close()
        world = all
        mouse = NSPoint(x: 1970, y: 1425)
        bar.clicked()
        world = [one(40011, petitMac, 101, 900, 500, 220, 260)] + all
        check(never(), "so are those in its window, right after a click on another icon")
        bar.close()
        world = all
        bar.clicked()
        check(!bar.isOpen, "and that icon is not taken for Petit Mac's")
        bar.close()
        // begins where the menu begins that had to move to the left
        let beside = one(312, center, 25, 2276, 1410, 32, 30)
        check(
            Windows([beside, edge]).icon(over: pushed.frame, clicked: edge) == edge,
            "nor is one near the edge of the display")
        // so there is no guess
        let crowded = all + [one(28795, center, 25, 1900, 1410, 32, 30), one(28796, center, 25, 3600, 1274, 32, 33)]
        let swapped = crowded.map { one -> Windows.One in
            var one = one
            one.number = [28789: 28790, 28790: 28789][one.number] ?? one.number
            return one
        }
        bar.watch(false)
        world = crowded
        bar.watch(true)
        mouse = NSPoint(x: 3740, y: 1290)
        bar.clicked()
        world = [menuRight] + swapped
        check(
            wait(1) { bar.isOpen } && bar.icon == right.frame,
            "the lid lies on the icon, also when that has another number since the click")
        away()
        world = [menu] + crowded
        mouse = NSPoint(x: 3740, y: 1290)
        bar.clicked()
        world = [menu] + swapped
        check(never(0.7), "and a menu that is slow to leave the other display is not covered there")
        away()
        bar.watch(false)
        bar.watch(true)
        for (place, its) in [(NSPoint(x: 2010, y: 1425), menu), (NSPoint(x: 3740, y: 1290), menuRight)] {
            mouse = place
            bar.clicked()
            world = [its] + all
            _ = wait(1) { bar.isOpen }
            away()
        }

        // reaches only this program
        func spaceChanges() {
            NSWorkspace.shared.notificationCenter.post(
                name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
        }
        mouse = NSPoint(x: 2050, y: 1300)
        bar.clicked(at: NSPoint(x: 2010, y: 1425))
        check(bar.isOpen, "it counts where the click was, not where the pointer is by now")
        mouse = NSPoint(x: 2010, y: 1425)
        if !bar.isOpen { bar.clicked() }
        world = [menu] + all
        _ = wait(0.3) { false }
        spaceChanges()
        check(bar.isOpen, "when only the other display changes its Space, the panel stays over Petit Mac's menu")
        bar.open(.main, at: .menu(menu.frame))
        away()
        mouse = NSPoint(x: 2010, y: 1425)
        bar.clicked()
        world = [menu] + all
        _ = wait(0.3) { false }
        let panel = NSApp.windows.first { $0 is PanelWindow && $0.isVisible }
        let before = looks
        // Petit Mac hears of a click in the panel first, and closes its menu
        world = all
        _ = wait(1) { looks > before }
        NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        ).map { panel?.sendEvent($0) }
        check(!wait(1.1) { !bar.isOpen }, "after a click in the panel it stays, also when Petit Mac was faster")
        if !bar.isOpen {
            bar.open(.main)
            _ = wait(1.1) { false }
        }
        mouse = NSPoint(x: 3740, y: 1290)
        bar.clicked()
        panel?.resignKey()
        check(
            covers(menuRight),
            "it moves to the icon on the other display, where Petit Mac's menu then takes the keyboard")
        if !bar.isOpen { bar.open(.main) }
        _ = wait(1.1) { false }
        spaceChanges()
        check(!bar.isOpen, "without that menu it goes when the Space changes")
        bar.close()
        bar.watch(false)
        bar.look = plain

        // Petit Mac was quit and opened again, faster than we look: a new program, new windows, new icons.
        bar.watch(true)
        mouse = NSPoint(x: 2010, y: 1425)
        bar.clicked()
        world = [menu] + all
        _ = wait(1) { bar.isOpen }
        world = all
        _ = wait(1) { !bar.isOpen }
        let again: pid_t = 90210
        let new = all.map { one -> Windows.One in
            var one = one
            if one.owner == petitMac { one.owner = again }
            if [28780, 28786, 28789, 28790].contains(one.number) { one.number += 5000 }
            return one
        }
        world = new
        bar.petitMac = { [again] }
        bar.clicked()
        world = [one(40009, again, 101, 1997, 1240, 276, 168)] + new
        check(wait(1) { bar.isOpen } && covers(menu), "Petit Mac may be opened again in between")
        world = new
        _ = wait(1) { !bar.isOpen }
        bar.watch(false)
        world = all

        // Should macOS not tell us about clicks on icons, their number does.
        let deaf = MenuBar(Model(p), unseen: true)
        var clicks: UInt32 = 0
        deaf.isOneWindow = false
        deaf.look = { _ in Windows(world) }
        deaf.pointer = { mouse }
        deaf.petitMac = { [petitMac] }
        deaf.isGame = { $0 == game }
        deaf.displays = bar.displays
        // not those that somebody really holds down meanwhile
        var keys: NSEvent.ModifierFlags = .option
        deaf.howManyClicks = { clicks }
        deaf.keysDown = { keys }
        deaf.watch(true)
        deaf.count()
        world = [menu] + all
        check(!wait(0.4) { deaf.isOpen }, "no click, no panel")
        world = all
        clicks = 7
        deaf.count()
        world = [menu] + all
        check(!wait(0.4) { deaf.isOpen }, "with Option held down, Petit Mac's own menu stays")
        world = all
        keys = []
        clicks = 1
        deaf.count()
        world = [menu] + all
        check(wait(1) { deaf.isOpen }, "a click on the icon is also noticed by the number of clicks")
        deaf.clicked()
        check(
            deaf.isOpen && !wait(0.3) { !deaf.isOpen }, "being told about the same click a little later changes nothing"
        )
        world = all
        _ = wait(1) { !deaf.isOpen }
        deaf.clicked()
        check(deaf.isOpen, "from then on what we are told counts")
        deaf.watch(false)

        let started = Date()
        for _ in 0..<20 { _ = Windows.now() }
        let each = -started.timeIntervalSinceNow / 20 * 1000
        print("       one look at the real windows takes \(String(format: "%.2f", each)) ms")
        check(each < 8, "a look is quick")
    }

    func petitMacsMenu() throws {
        let p = try home("menu")
        let model = Model(p)
        let stand = Stand(p, package)
        model.owner = stand
        try Layer(p).install()  // which reads our switch for the overlay
        func petitMacSays(_ on: Bool) throws {
            try JSONSerialization.data(withJSONObject: ["enableMetalHUD": on, "frameRateLimit": 120]).write(
                to: URL(fileURLWithPath: p.petitMacSettings), options: .atomic)
        }
        func note() -> String { (try? String(contentsOfFile: p.overlay, encoding: .utf8)) ?? "none" }
        check(!Overlay.isOn(p), "without settings of Petit Mac the FPS overlay is off")
        try petitMacSays(false)
        model.setOverlay(on: true)
        check(model.report.overlay && note() == "1 0", "it can be turned on")
        model.setOverlay(on: false)
        check(!model.report.overlay && note() == "none", "and off again, which leaves nothing behind")
        try petitMacSays(true)
        model.look()
        check(model.report.overlay, "Petit Mac's own switch counts")
        model.setOverlay(on: false)
        check(!model.report.overlay && note() == "0 1", "ours can turn it off as well")
        try petitMacSays(false)
        check(!Overlay.isOn(p) && note() == "none", "when Petit Mac's switch is changed, ours no longer counts")
        try petitMacSays(true)
        check(Overlay.isOn(p), "so turning it on there works")
        check(!Report(p).overlayWaits, "without a game there is nothing to wait for")
        let playing = try pretendGame(p)
        func library(_ says: String) throws -> Report {
            try "Petit Boost 1.0 (x)\n\(says)\nloaded, waiting for the first image\n".write(
                toFile: p.gameLog, atomically: true, encoding: .utf8)
            return Report(p)
        }
        check(
            try library(
                "fps overlay: off\nfps overlay: comes only with the next start, now it would stop smoother motion"
            ).overlayWaits,
            "a game with smoother motion that was started without the overlay gets it with the next start")
        check(try !library("fps overlay: off").overlayWaits, "any other game gets it at once")
        try petitMacSays(false)
        check(
            try !library(
                "fps overlay: off\nfps overlay: comes only with the next start, now it would stop smoother motion"
            ).overlayWaits, "and an overlay that is off waits for nothing")
        end(playing)
        try? files.removeItem(atPath: p.gameLog)
        try petitMacSays(true)
        for text in ["", "1", "0 0", "1 1", "yes", "0 1 "] {
            try text.write(toFile: p.overlay, atomically: true, encoding: .utf8)
            check(Overlay.isOn(p) && note() == "none", "a damaged file (\(text)) is ignored")
        }
        model.setOverlay(on: false)
        try petitMacReplaces(p, with: unknown)
        model.look()
        check(
            model.report.overlay && !model.report.hasLibrary && note() == "0 1",
            "with graphics files we don't know only Petit Mac's own switch counts")
        try petitMacReplaces(p, with: SelfTest.original)
        try Layer(p).install()
        model.look()
        check(!model.report.overlay && model.report.hasLibrary, "and ours again as soon as our library is back")
        try (package.info["PetitBoostLibraryBuild"] as? String ?? "?").write(
            toFile: p.support + "/paused", atomically: true, encoding: .utf8)
        model.look()
        check(model.report.overlay && !model.report.hasLibrary, "the same while the fixes have switched themselves off")
        Pause.end(p)

        try Data().write(to: URL(fileURLWithPath: p.loginItem))
        let open = URL(fileURLWithPath: p.home + "/petit-mac-is-open")
        try Data().write(to: open)
        func says(_ note: [String: String]?, _ title: String, _ when: String) throws {
            unlink(p.gameRecord)
            if let note {
                try JSONSerialization.data(withJSONObject: note).write(
                    to: URL(fileURLWithPath: p.gameRecord), options: .atomic)
            }
            var r = Report(p)
            r.background = true
            check(r.words.title == title, "\(when): \(r.words.title). \(r.words.detail)")
        }
        try says(nil, "The game isn't installed", "Petit Mac has no notes yet")
        try says(["status": "installing"], "The game is being installed", "it notes \"installing\"")
        try says(
            ["status": "installing", "installedVersion": "1.0.0"], "The game is being updated",
            "the same with an older version")
        try files.removeItem(at: open)
        try says(
            ["status": "installing", "installedVersion": "1.0.0"], "The download is paused",
            "the same, but Petit Mac was closed meanwhile")
        try files.moveItem(atPath: p.home + "/Applications/PetitMac.app", toPath: p.home + "/aside")
        try says(
            ["status": "installed", "installedVersion": "1.0.0"], "Petit Mac is missing",
            "Petit Mac was thrown away, its folder is still there")
        try files.moveItem(atPath: p.home + "/aside", toPath: p.home + "/Applications/PetitMac.app")
        try Data().write(to: open)
        for (status, title) in [
            ("paused", "The download is paused"), ("notInstalled", "The game isn't installed"), ("installed", "Ready"),
        ] { try says(["status": status, "installedVersion": "1.0.0"], title, "it notes \"\(status)\"") }

        model.look()
        // a stand-in for Wine's own way to end everything
        let game = try pretendGame(p)
        let server = p.wine + "/bin/wineserver"
        try "#!/bin/sh\n[ \"$1 $WINEPREFIX\" = \"-k \(p.windowsFolder)\" ] && /bin/kill -9 \(game)\n".write(
            toFile: server, atomically: true, encoding: .utf8)
        chmod(server, 0o755)
        model.look()
        model.ask(.quitPetitMac)
        check(model.report.isPlaying && PetitMac.isOpen(p) && Playing(p).game == game, "asking does nothing yet")
        model.ask(.stopGame)
        model.answer(.stopGame)
        check(
            model.working && wait(10) { !model.working } && Playing(p).game == nil && model.page == .main
                && model.problem == nil, "Stop Game ends the game: \(model.problem ?? "no problem")")
        waitpid(game, nil, 0)
        let stubborn = try pretendGame(p)
        try "#!/bin/sh\necho no\n".write(toFile: server, atomically: true, encoding: .utf8)
        chmod(server, 0o755)
        model.ask(.stopGame)
        model.answer(.stopGame)
        check(
            wait(15) { !model.working } && model.page == .main
                && model.problem == "The game did not stop. Wine says: no\n",
            "if that fails it says so: \(model.problem ?? "nothing")")
        model.ask(.quitPetitMac)
        model.answer(.quitPetitMac)
        check(
            wait(15) { !model.working } && PetitMac.isOpen(p) && stand.closed == 0 && model.problem != nil,
            "then Petit Mac is not quit either, it would leave the game behind")
        try "#!/bin/sh\n/bin/kill -9 \(stubborn)\n".write(toFile: server, atomically: true, encoding: .utf8)
        chmod(server, 0o755)
        model.ask(.quitPetitMac)
        model.answer(.quitPetitMac)
        check(
            wait(15) { !model.working } && Playing(p).game == nil && !PetitMac.isOpen(p) && stand.closed == 1,
            "Quit Both ends the game, quits Petit Mac and closes the panel")
        end(stubborn)
        try Data().write(to: open)
        model.look()
        model.quitPetitMac()
        check(!PetitMac.isOpen(p) && stand.closed == 2, "without a game Quit Petit Mac does it at once")
    }
}
