import Foundation

/// Names and fixed facts used throughout the app.
enum Known {
    static let label = "com.user.petitboost"  // our login item
    static let petitMacID = "dev.petitmac.launcher"
    static let game = "PetitPlanet.exe"
    /// The version of the game that Sources/GameLibrary/Shaders was made for. With a later one some speedups may no
    /// longer find their shader.
    static let gameVersion = "1.0.0"
    /// Petit Mac's graphics layer file this was tested with: DXMT 0.81, shipped with Petit Mac 0.2.5.
    static let original = Original(
        size: 31_746_496, sha256: "d55c2c9f709fa7d010a0f9395533fcf59305e7eca683303137af790613e90916", version: "v0.81")

    /// Tests may name a small stand-in for that file. Never used for the real home folder.
    static func practiceOriginal(_ home: String) -> Original? {
        guard
            let words = try? String(contentsOfFile: home + "/stand-in-original", encoding: .utf8).split(separator: " "),
            words.count == 3, let size = Int64(words[0])
        else { return nil }
        return Original(size: size, sha256: String(words[1]), version: String(words[2]))
    }
}

struct Original {
    let size: Int64, sha256: String, version: String
}

/// What can be switched off. A switch that is off is an empty file named off-<name> in our support folder. "Smoother
/// motion", the steady icon and the item names are the other way round: they stay off until there is a file on-smooth,
/// on-icon or on-names.
enum Fix: String, CaseIterable, Identifiable {
    case graphics, smooth, window, pointer, dock, timer, monitor, icon, names, news
    var id: String { rawValue }
    var startsOff: Bool { [.smooth, .icon, .names].contains(self) }
    /// The file that is there when the switch is not as at the start.
    var file: String { (startsOff ? "on-" : "off-") + rawValue }

    /// The switches that do something. build.sh notes which names the library asks for; the rest is done by this app.
    static let shown: [Fix] = {
        var known = (Package.current?.info["PetitBoostSwitches"] as? String ?? "").split(separator: " ").compactMap {
            Fix(rawValue: String($0))
        }
        // a library from before there were switches
        if known.isEmpty { known = [.graphics, .window, .pointer, .timer] }
        return allCases.filter {
            [.monitor, .names, .news].contains($0) || $0 == .icon && SteadyIcon.isPossible || known.contains($0)
        }
    }()

    var title: String {
        switch self {
        case .graphics: "Faster graphics"
        case .smooth: "Smoother motion"
        case .window: "Keep the game full screen"
        case .pointer: "Let the pointer leave the game"
        case .dock: "One icon in the Dock"
        case .timer: "Precise frame timing"
        case .monitor: "Open on the main display"
        case .icon: "Steady menu bar icon"
        case .names: "Item names"
        case .news: "Warn me about bad updates"
        }
    }

    /// One line, because the panel is small.
    var detail: String {
        switch self {
        case .graphics: "Less work per frame, no visible change."
        case .smooth: "Adds in-between frames, with a slight delay."
        case .window: "Also when you open or close the lid."
        case .pointer: "Push it against the edge to get out."
        case .dock: "Petit Mac's. Quit it and the game quits too."
        case .timer: "Short waits in the game end on time."
        case .monitor: "Even after displays came and went."
        case .icon: "Stays the same while you play."
        case .names: "Over the icons in the building list and bag."
        case .news: "Only if one breaks something."
        }
    }

    /// The rest, shown while the pointer rests on a switch.
    var help: String {
        switch self {
        case .graphics:
            "Images stay compressed in memory, and the most expensive drawing steps are done in a faster way. Single pixels can differ a little from the original, the picture as a whole does not."
        case .smooth:
            "Shows a generated frame between every two real ones. The game loses about 5% of its real frames, reacts up to about 15 ms later and needs about 1 GB more memory. Name tags, legs, leaves and particles can show small flaws."
        case .window: "The game fills the display again after you open or close the lid, or plug a display in or out."
        case .pointer:
            "Push the pointer against the edge of the game for about a quarter of a second to reach your other display."
        case .dock:
            "The game shows no icon of its own while Petit Mac is open. Petit Mac's icon takes you back to the game, and quitting Petit Mac quits the game as well."
        case .timer: "Frames come at more even intervals. Your Mac's settings stay as they are."
        case .monitor:
            "The game starts on the display you use as the main one, even if it was somewhere else the last time."
        case .icon:
            "Petit Mac changes its icon while the game runs, and nothing can stop that from outside. With this, Petit Boost shows the same icon and never changes it. Turn off Petit Mac's own one in System Settings > Menu Bar."
        case .names:
            "While the game lets the pointer go, as it does for every list, Petit Boost looks at its window from outside, as a program for screen sharing does, recognises the items, and writes their names over them. At each start of the game macOS asks you to choose that window, or you allow Petit Boost once to find it by itself. It looks at no other. It also remembers how many you had, because Glen's shop doesn't show it. All of that stays on this Mac. It only looks and plays nothing. But HoYoverse forbids unofficial extras and has been closing accounts of cheaters and script users, and nobody can promise that this one is tolerated."
        case .news:
            "Looks for a new version of the game every few hours, but never while you play. After an update it checks whether Petit Mac has everything the new version asks for, whether other players report trouble, and later how the game ran. You hear about it only if something speaks against the update, before you start the game if possible."
        }
    }
}

/// Where everything lives. With --home every path moves into that stand-in folder, and nothing outside it is touched.
struct Places {
    let home: String
    let practice: Bool  // true for a stand-in home

    /// The real home comes from the user database, not from $HOME, so a changed environment can't lead us astray.
    init(practiceHome: String? = nil) {
        if let folder = practiceHome {
            practice = true
            home = realPath(folder) ?? folder
        } else {
            practice = false
            home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        }
    }

    var petitMac: String { home + "/Library/Application Support/PetitMac" }
    var runtime: String { petitMac + "/Runtime" }
    var layer: String { runtime + "/dxmt/wine/x86_64-unix" }
    var layerVersion: String { runtime + "/dxmt/version" }
    var windowsFolder: String { petitMac + "/Prefix" }
    var gameRecord: String { petitMac + "/game-install.json" }  // what Petit Mac notes about the installed game
    var petitMacSettings: String { petitMac + "/preferences.json" }
    var wine: String { runtime + "/wswine.bundle" }

    var support: String { home + "/Library/Application Support/Petit Boost" }
    var spare: String { support + "/Original" }  // a second copy of Petit Mac's own file
    var agentLock: String { support + "/background" }  // held by the background part while it runs
    var versions: String { support + "/game-versions.json" }  // what we know about versions of the game, see News.swift
    var findings: String { support + "/game-findings.json" }  // what we found out about them, see Findings.swift
    var letter: String { support + "/report.txt" }  // the same as a text for an issue
    var trials: String { support + "/trials.txt" }  // written by the game library, see trials.h
    var overlay: String { support + "/fps-overlay" }  // our own setting for the FPS overlay, see PetitMac.swift
    var unnamed: String { support + "/items-without-a-name.json" }  // small pictures of them, see Names/Unnamed.swift
    var amounts: String { support + "/item-amounts.json" }  // how many of each item you had, see Names/Amounts.swift
    // held by the helper that shows the item names while it runs, see Names/Helper.swift
    var namesLock: String { support + "/names" }
    var logs: String { home + "/Library/Logs" }
    var log: String { logs + "/PetitBoost.log" }  // written by this app
    var gameLog: String { logs + "/PetitBoost.txt" }  // written by the library, new at each start of the game
    var loginItems: String { home + "/Library/LaunchAgents" }
    var loginItem: String { loginItems + "/\(Known.label).plist" }

    /// Where the app may live, the preferred folder first.
    var appFolders: [String] { practice ? [home + "/Applications"] : ["/Applications", home + "/Applications"] }

    func isOn(_ fix: Fix) -> Bool { has(fix.file) == fix.startsOff }
    func set(_ fix: Fix, on: Bool) throws { try put(fix.file, there: on == fix.startsOff) }

    /// Item names: only that of the item under the pointer. The panel and a key can change it.
    var onlyPointed: Bool { has("names-only-pointed") }
    func set(onlyPointed on: Bool) throws { try put("names-only-pointed", there: on) }

    /// The language of the item names, nil for that of the game.
    var namesLanguage: Language? {
        (try? String(contentsOfFile: support + "/names-language", encoding: .utf8)).flatMap {
            Language(code: $0.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
    func set(namesLanguage new: Language?) throws {
        guard let new else { return try put("names-language", there: false) }
        try makeFolder(support)
        try Data(new.rawValue.utf8).write(to: URL(fileURLWithPath: support + "/names-language"), options: .atomic)
    }

    /// The helper for the item names waits for you to choose the game's window. The panel shows a button then.
    var namesWait: Bool { has("names-wait") }
    func set(namesWait on: Bool) throws { if on != namesWait { try put("names-wait", there: on) } }
    /// You want to choose it now. `takesChoice`: true once after that.
    func chooseWindow() throws { try put("names-choose", there: true) }
    func takesChoice() -> Bool { unlink(support + "/names-choose") == 0 }

    /// macOS' Screen Recording permission, as far as we know (see Permission). With it nobody has to choose.
    var maySee: Bool { has("names-may-see") }
    func set(maySee on: Bool) throws { if on != maySee { try put("names-may-see", there: on) } }
    /// You clicked on it in the panel. `takesWish`: true once after that. `askedToSee`: macOS was asked, and you have
    /// not answered yet.
    func wishToSee() throws { try put("names-wish-to-see", there: true) }
    func takesWish() -> Bool { unlink(support + "/names-wish-to-see") == 0 }
    var askedToSee: Bool { has("names-asked-to-see") }
    func set(askedToSee on: Bool) throws { if on != askedToSee { try put("names-asked-to-see", there: on) } }

    /// Newer pictures of the items than the app's own. They come without a new app, because a new one would lose the
    /// permission. The next app has them inside.
    var newNames: String { support + "/names.bin" }

    /// A switch is an empty file in our support folder. Only whether it is there counts.
    private func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: support + "/" + name) }
    private func put(_ name: String, there: Bool) throws {
        let file = support + "/" + name
        if !there {
            if unlink(file) != 0, errno != ENOENT { throw Trouble(errno, "The switch could not be saved") }
        } else {
            try makeFolder(support)
            guard let f = openFile(file, O_WRONLY | O_CREAT | O_CLOEXEC, 0o644) else {
                throw Trouble(errno, "The switch could not be saved")
            }
            close(f)
        }
    }
}

/// The app bundle this program belongs to, and what it carries.
struct Package {
    let path: String  // …/Petit Boost.app

    /// The program runs either as the app itself or as the background part inside it.
    static var current: Package? {
        // Not URL.resolvingSymlinksInPath: that shortens /private/tmp to /tmp, and then two names of one place differ.
        let path = realPath(Bundle.main.bundlePath) ?? Bundle.main.bundlePath
        guard
            let end = path.range(of: ".app/")?.lowerBound
                ?? (path.hasSuffix(".app") ? path.index(path.endIndex, offsetBy: -4) : nil)
        else { return nil }
        return Package(path: path[..<end] + ".app")
    }

    static let name = "Petit Boost.app"
    var info: [String: Any] { (NSDictionary(contentsOfFile: path + "/Contents/Info.plist") as? [String: Any]) ?? [:] }
    var version: String { info["CFBundleShortVersionString"] as? String ?? "0" }
    var build: String { info["CFBundleVersion"] as? String ?? "0" }
    var program: String { path + "/Contents/MacOS/PetitBoost" }
    /// The part that is always there. It is called like the app, because macOS shows its name with notifications.
    var background: String { path + "/Contents/Library/LoginItems/Petit Boost.app/Contents/MacOS/PetitBoost" }
    var libraryFile: String { path + "/Contents/Resources/winemetal.so" }
    // the pictures of the items
    var names: String { path + "/Contents/Library/LoginItems/Petit Boost.app/Contents/Resources/names.bin" }

    /// Our library, checked against the value written into the app when it was built.
    func library() throws -> (data: Data, sha256: String) {
        guard let data = FileManager.default.contents(atPath: libraryFile),
            let expected = info["PetitBoostLibrary"] as? String, hex(data) == expected
        else { throw Trouble("This copy of Petit Boost is damaged. Build or copy it again.") }
        return (data, expected)
    }
}
