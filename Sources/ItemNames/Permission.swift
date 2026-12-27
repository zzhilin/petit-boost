import AppKit
import ScreenCaptureKit

/// macOS' Screen Recording permission. With it nobody has to choose the game's window at each start (see Sight). It is
/// asked for only when you click on it in the panel. macOS gives it to the background part, and what that starts has it
/// as well. It holds for exactly this version of the program: after an update of the app macOS wants to be asked anew.
final class Permission {
    private let places: Places, program: String
    private var clock: Timer?, end = Date.distantPast, isLooking = false, waiting: [(Bool) -> Void] = []
    var changed: (Bool) -> Void = { _ in }
    // while everything is removed: nothing may be written any more
    var isStopped = false {
        didSet {
            if isStopped {
                clock?.invalidate()
                clock = nil
            }
        }
    }

    init(_ places: Places, _ program: String) {
        self.places = places
        self.program = program
    }

    /// For this program. It asks nothing. In a stand-in home a file takes its place.
    static func isGiven(_ places: Places) -> Bool {
        places.practice
            ? FileManager.default.fileExists(atPath: places.home + "/may-see") : CGPreflightScreenCaptureAccess()
    }

    /// Looks whether it is given now. A program that runs can go on hearing the old answer, so a new one of ours looks.
    func look(_ then: @escaping (Bool) -> Void = { _ in }) {
        guard !isStopped else { return }
        waiting.append(then)
        guard !isLooking else { return }
        isLooking = true
        DispatchQueue.global(qos: .utility).async { [self] in
            let isGiven = run(program, ["--may-see"] + home, limit: 10).status == 0
            DispatchQueue.main.async { [self] in
                isLooking = false
                guard !isStopped else {
                    waiting = []
                    return
                }
                if isGiven != places.maySee {
                    do { try places.set(maySee: isGiven) } catch { Log.note("Screen Recording permission: \(error)") }
                    Log.note("Screen Recording permission: \(isGiven ? "given" : "not given any more")")
                    changed(isGiven)
                }
                if isGiven {
                    clock?.invalidate()
                    clock = nil
                    try? places.set(askedToSee: false)
                }
                let all = waiting
                waiting = []
                all.forEach { $0(isGiven) }
            }
        }
    }

    /// You clicked on it. After an update the old entry is still in System Settings, switched on, but it fits only the
    /// program from before. So ours is taken out first, and no other app's.
    func ask() {
        look { [self] isGiven in
            guard !isGiven else { return }
            try? places.set(askedToSee: true)
            end = Date() + 600
            clock?.invalidate()
            clock = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                guard let self else { return }
                if Date() > end {
                    clock?.invalidate()
                    clock = nil
                } else {
                    look()
                }
            }
            guard !places.practice else { return }  // a test must not make macOS ask anything
            DispatchQueue.global(qos: .userInitiated).async {
                Permission.forget()
                DispatchQueue.main.async {
                    Log.note("Screen Recording permission: macOS asks you now")
                    _ = CGRequestScreenCaptureAccess()
                }
            }
        }
    }

    /// Looks at the list of windows once, where nothing is in the way yet: should macOS want to know once more whether
    /// you mean it, it asks now and not in the game.
    func tryOut() {
        guard !places.practice else { return }
        DispatchQueue.global(qos: .utility).async { [self] in
            Log.note(
                "Screen Recording permission: tried out, answer \(run(program, ["--may-see", "--look"], limit: 300).status)"
            )
        }
    }

    /// Takes our own entry out of System Settings. macOS keeps it under the name of the app, because the login item
    /// belongs to that, and not under that of the background part.
    static func forget() {
        for name in [Known.label, Known.label + ".agent"] {
            _ = run("/usr/bin/tccutil", ["reset", "ScreenCapture", name])
        }
    }

    /// What the new program does: ends with 0 when it is given.
    static func answer(_ places: Places, look: Bool) -> Never {
        guard isGiven(places) else { exit(1) }
        guard look, !places.practice else { exit(0) }
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { _, error in
            exit(error == nil ? 0 : 2)
        }
        RunLoop.main.run()
        exit(3)
    }

    private var home: [String] { places.practice ? ["--home", places.home] : [] }
}
