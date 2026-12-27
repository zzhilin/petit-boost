import AppKit
import CoreServices

/// Tells when something happened that is worth a look: Petit Mac's runtime folder or our switches changed, Petit Mac or
/// the game was opened or closed. It only listens to events from macOS and does nothing at all in between.
final class Watcher: NSObject {
    private let places: Places
    private let quiet: Double  // wait until nothing more has happened for this long
    private let changed: (String) -> Void  // always called on the main thread
    var petitMac: (_ opened: Bool) -> Void = { _ in }  // it was opened, or it came to the front
    var elsewhere: () -> Void = {}  // you went on to an app that has nothing to do with the game
    private var stream: FSEventStreamRef?
    private var running: NSKeyValueObservation?
    private var ends: [pid_t: DispatchSourceProcess] = [:]
    private var next: DispatchWorkItem?, due = Date.distantPast
    private lazy var runtime = (realPath(places.runtime) ?? places.runtime) + "/"

    init(_ places: Places, quiet: Double = 0.5, changed: @escaping (String) -> Void) {
        self.places = places
        self.quiet = quiet
        self.changed = changed
    }

    func start() {
        let folders = [places.runtime, places.support].map { realPath($0) ?? $0 }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagIgnoreSelf)
        stream = FSEventStreamCreate(
            nil,
            { _, me, _, _, _, _ in
                Unmanaged<Watcher>.fromOpaque(me!).takeUnretainedValue().soon("files changed")
            }, &context, folders as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, flags)
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }

        let center = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
        ] {
            center.addObserver(self, selector: #selector(app), name: name, object: nil)
        }
        // These messages leave out programs without an icon in the Dock, and while Petit Mac is open the game is one of
        // them (Sources/GameLibrary/dock.h). This list has them all.
        running = NSWorkspace.shared.observe(\.runningApplications, options: [.old, .new]) { [weak self] _, change in
            guard let self else { return }
            let apps = (change.newValue ?? []) + (change.oldValue ?? [])  // only those that came or went
            if apps.contains(where: { $0.executableURL?.path.hasPrefix(self.runtime) == true }) {
                soon("the game was opened or closed")
            }
        }
    }

    func stop() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        running = nil
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
        ends.values.forEach { $0.cancel() }
        ends = [:]
        next?.cancel()
    }

    /// Tells as soon as one of these programs has ended.
    func watchEnd(of pids: [pid_t]) {
        for pid in pids where ends[pid] == nil {
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            source.setEventHandler { [weak self] in
                self?.ends.removeValue(forKey: pid)?.cancel()
                self?.soon("a program of the game ended")
            }
            ends[pid] = source
            source.resume()
        }
    }

    @objc private func app(_ n: Notification) {
        guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        let isPetitMac = app.bundleIdentifier == Known.petitMacID
        guard isPetitMac || app.executableURL?.path.hasPrefix(runtime) == true else {
            if n.name == NSWorkspace.didActivateApplicationNotification, app.activationPolicy == .regular {
                elsewhere()
            }
            return
        }
        if isPetitMac, n.name == NSWorkspace.didActivateApplicationNotification {
            petitMac(false)
            return
        }
        if isPetitMac, n.name == NSWorkspace.didLaunchApplicationNotification { petitMac(true) }
        soon(isPetitMac ? "Petit Mac was opened or closed" : "the game was opened or closed")
    }

    /// With `after` it only makes sure that there is a look by then. One that is due earlier is not put off.
    func soon(_ why: String, after delay: Double? = nil) {
        let at = Date().addingTimeInterval(delay ?? quiet)
        if delay != nil, next != nil, due < at { return }
        next?.cancel()
        due = at
        let work = DispatchWorkItem { [weak self] in
            self?.next = nil
            self?.changed(why)
        }
        next = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (delay ?? quiet), execute: work)
    }
}
