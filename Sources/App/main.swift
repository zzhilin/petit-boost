import AppKit

let usage = """
    Petit Boost puts its fixes into Petit Mac and keeps them there.

      (no option)          shows the panel, which otherwise opens with Petit Mac's icon in the menu bar
      --status             says how things are (ends with 0 when all is well)
      --install            puts everything in place and starts the helper
      --repair             checks the fixes and the saved display once and puts them right
                           (ends with 3 when that has to wait until the game has closed)
      --remove             puts Petit Mac's original file back and removes everything
      --programs           lists what the game's program files ask for and Petit Mac's Wine doesn't have
      --snapshot <file>    draws the panel into a picture without showing it
      --home <folder>      uses a stand-in home folder; nothing outside it is touched
    """

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn_") }

func value(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: name) else { return nil }
    guard i + 1 < arguments.count, !arguments[i + 1].hasPrefix("--") else {
        quit("\(name) needs a value.\n\n\(usage)", 2)
    }
    return arguments[i + 1]
}

func quit(_ text: String, _ code: Int32) -> Never {
    fputs(text + "\n", code == 0 ? stdout : stderr)
    exit(code)
}

/// Runs a command and turns a problem into words and an exit code.
func attempt(_ work: () throws -> Void) -> Never {
    do { try work() } catch { quit("\(error)", 1) }
    exit(0)
}

#if TESTS
    // Plays the game or Wine in the tests. Ends by itself, after so many seconds and with this code.
    if arguments.first == "--stand-in" {
        // one that macOS knows as an app without an icon
        if arguments.contains("app") { NSApplication.shared.setActivationPolicy(.accessory) }
        // and that quits when it is asked to
        if arguments.contains("polite") {
            alarm(60)
            NSApplication.shared.run()
        }
        sleep(arguments.count > 1 ? UInt32(arguments[1]) ?? 120 : 120)
        exit(arguments.count > 2 ? Int32(arguments[2]) ?? 0 : 0)
    }
#endif

var options = [
    "--status", "--install", "--repair", "--remove", "--programs", "--snapshot", "--home", "--agent", "--icon", "--as",
    "--unseen", "--names", "--may-see", "--look", "--help",
]
#if TESTS
    options += ["--self-test", "--list", "--only"]
#endif
for (i, word) in arguments.enumerated() where word.hasPrefix("--") || i == 0 {
    if !options.contains(word) { quit("Unknown option: \(word)\n\n\(usage)", 2) }
}
if let folder = value("--home"), !FileManager.default.fileExists(atPath: folder) {
    quit("There is no folder \(folder).", 2)
}

#if TESTS
    if arguments.contains("--self-test") {  // Scripts/test.sh starts it
        let test = SelfTest(in: value("--home"))
        test.only = value("--only")
        exit(arguments.contains("--list") ? test.list() : test.run())
    }
#endif

let places = Places(practiceHome: value("--home"))
// the login item says so. Opened in any other way, the inner app acts like the app itself
let isAgent = arguments.contains("--agent")

if arguments.contains("--help") {
    quit(usage, 0)
} else if let folder = value("--icon") {
    attempt { try Icon.writeSet(to: folder) }
} else if arguments.contains("--status") {
    let report = Report(places)
    print(report.text)  // an answer, not an error, so it goes to the normal output in any case
    exit(report.isGood ? 0 : 1)
} else if arguments.contains("--programs") {  // in the form KnownPrograms.swift has it
    switch Programs(places, stop: { false }).look() {
    case .done(let list):
        print(list.map(\.line).joined(separator: "\n"))
        exit(0)
    case .unable(let why): quit(why, 1)
    case .later: quit("The game is running.", 3)
    }
} else if arguments.contains("--install") {
    attempt {
        guard let package = Package.current else { throw Trouble("Start this from the app.") }
        Log.file = places.log
        var setup = Setup(places)
        setup.tell = {
            print($0)
            Log.note($0)
        }
        try setup.install(from: package)
        let now = Report(places).words
        print("Done. \(now.title). \(now.detail)")
    }
} else if arguments.contains("--repair") {
    attempt {
        let guarded = try Guard.take(places)
        defer { guarded.release() }
        let fixes = try Layer(places).install()
        print(Setup.words(fixes))
        if places.isOn(.monitor) { print(Setup.words(try SavedDisplay(places).correct())) }
        if fixes == .waiting { exit(3) }
    }
} else if arguments.contains("--remove") {
    attempt {
        var setup = Setup(places)
        setup.tell = { print($0) }
        try setup.remove()
        print("Petit Boost is removed. The app itself can now be thrown away.")
    }
} else if let file = value("--snapshot") {
    attempt {
        let name = value("--as")
        let all = Snapshot.states + Snapshot.more
        let model: Model
        if let name {
            guard let sample = all.first(where: { $0.name == name }) else {
                throw Trouble("Unknown state. Known are: " + all.map(\.name).joined(separator: ", "))
            }
            model = Snapshot.model(sample, places)
        } else {
            model = Model(places)
        }
        try Snapshot.write(model, to: file)
        print(file)
    }
} else if arguments.contains("--names") {  // started by the background part while you play
    // kept in a variable, like the background part below
    let helper = NamesHelper(places, unseen: value("--unseen").flatMap(Double.init))
    helper.run()
} else if arguments.contains("--may-see") {  // asked by the background part
    Permission.answer(places, look: arguments.contains("--look"))
} else if isAgent {
    guard let package = Package.current else { quit("Start this from the app.", 2) }
    // kept in a variable: macOS itself does not hold on to it
    let agent = Agent(places, package, unseen: value("--unseen").flatMap(Double.init))
    agent.run()
} else {
    let app = Opening(places, unseen: value("--unseen").flatMap(Double.init))
    app.run()
}
