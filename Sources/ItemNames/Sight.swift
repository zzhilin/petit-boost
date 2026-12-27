import AppKit
import ScreenCaptureKit

/// What the helper sees of the game: its one window, and only while it is told to look. There are two ways to it.
/// Either you have allowed Petit Boost once to look at windows (see Permission), and it finds the game's by itself. Or
/// you choose it in macOS' own chooser at each start. For that, macOS asks for no permission, and then what does need
/// one is not used, because macOS would ask you a question: SCShareableContent, SCScreenshotManager and filters of our
/// own. To start with a choice that has expired ends in the same question. So it is forgotten when you are asked again,
/// when the screen is locked and when the Mac or the display goes to sleep. This is what Chromium does
/// (content/browser/media/capture/native_screen_capture_picker_mac.mm). Main thread only, except for the pictures.
final class Sight: NSObject, SCContentSharingPickerObserver, SCStreamOutput, SCStreamDelegate {
    /// What came of asking you.
    enum Answer: Equatable {
        case chosen
        case other(String)
        case nothing
        case failed(String)
    }  // other: whose window it was
    var answered: (Answer) -> Void = { _ in }
    /// The window is not seen any more, and why.
    var lost: (_ why: String, _ how: Loss) -> Void = { _, _ in }
    // nobody is looking at the display now; you have ended it in macOS' menu; anything else
    enum Loss { case away, stopped, other }
    /// macOS takes long to answer, so it may be asking you something.
    var waits: () -> Void = {}
    let isAllowed: Bool
    private(set) var isAsking = false
    var isChosen: Bool { choice != nil }

    private let game: pid_t, feed: Feed, queue = DispatchQueue(label: "the game's window", qos: .userInteractive)
    /// `ear`: a stream that never runs. A service of macOS remembers what you have chosen, and it can end while nobody
    /// looks, when memory is short or after a crash. Only streams are told, and to start one with the old choice would
    /// end in the question.
    private var choice: (filter: SCContentFilter, window: Int, ear: SCStream)?, isListening = false
    private var stream: SCStream?, shown: SCContentFilter?  // and the choice that it was started with
    private var isMoving = false, isWanted = false, pause = 0.1, size = (width: 0, height: 0), below = 0.0
    private var given = (width: 0, height: 0, pause: 0.0)  // the size and the pace that the stream was told last
    // since when it hasn't looked, and how often it did since you chose. Only for the log
    private var rested = Date(), looks = 0
    private var title = 0.0  // the same as `below`, for the queue

    init(_ game: pid_t, _ feed: Feed, isAllowed: Bool) {
        self.game = game
        self.feed = feed
        self.isAllowed = isAllowed
        super.init()
        feed.paced = { [weak self] pause in
            DispatchQueue.main.async {
                self?.pause = pause
                self?.settle()
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for (name, why) in [
            (NSWorkspace.willSleepNotification, "the Mac went to sleep"),
            (NSWorkspace.screensDidSleepNotification, "the display went to sleep"),
            (NSWorkspace.sessionDidResignActiveNotification, "somebody else used the Mac"),
        ] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.forget(why, .away)
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in self?.forget("the screen was locked", .away) }
    }

    // MARK: asking you

    /// With the permission nobody has to be asked: we tell macOS which window it is. Only this one, although the
    /// permission is for all of them.
    func find() {
        guard isAllowed, !isAsking else { return }
        guard let own = PicturePlace.window(of: game, in: .now())?.number else {
            answered(.failed("the game has no window now"))
            return
        }
        choice = nil
        settle()
        isAsking = true
        let late = DispatchWorkItem { [weak self] in self?.waits() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: late)
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, error in
            DispatchQueue.main.async { [self] in
                late.cancel()
                guard let window = content?.windows.first(where: { Int($0.windowID) == own }) else {
                    answer(.failed(error.map(Sight.words) ?? "the game's window is not in macOS' list"))
                    return
                }
                take(SCContentFilter(desktopIndependentWindow: window), own)
                answer(.chosen)
            }
        }
    }

    /// Opens macOS' chooser. The game's window must not lie above all others now, and nothing of ours may be on the
    /// display, or it doesn't work.
    func ask() {
        choice = nil
        settle()  // the new choice would end the old one anyway
        let picker = SCContentSharingPicker.shared
        if !isListening {
            isListening = true
            picker.add(self)
        }
        var offer = SCContentSharingPickerConfiguration()
        offer.allowedPickerModes = .singleWindow
        offer.allowsChangingSelectedContent = false
        offer.excludedBundleIDs = [Bundle.main.bundleIdentifier].compactMap { $0 }
        offer.excludedWindowIDs = Sight.others(of: game, in: .now())  // only the game's is left
        picker.defaultConfiguration = offer
        picker.maximumStreamCount = 1
        picker.isActive = true
        isAsking = true
        picker.present(using: .window)
    }

    func contentSharingPicker(
        _ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?
    ) {
        // even if nobody asked, for example when two choosers were open: macOS has forgotten the former choice by now
        DispatchQueue.main.async { [self] in
            choice = nil
            settle()
            let numbers = filter.includedWindows.map { Int($0.windowID) }
            let window = Sight.window(numbers, filter.contentRect.size, of: game, in: .now())
            if let window { take(filter, window) }
            answer(window == nil ? .other(Sight.owner(of: numbers)) : .chosen)
        }
    }
    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        DispatchQueue.main.async { [self] in if isAsking { answer(.nothing) } }
    }
    func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        DispatchQueue.main.async { [self] in if isAsking { answer(.failed(Sight.words(error))) } }
    }

    private func take(_ filter: SCContentFilter, _ window: Int) {
        choice = (filter, window, SCStream(filter: filter, configuration: SCStreamConfiguration(), delegate: self))
        rested = Date()
        looks = 0
        size = (
            Int((filter.contentRect.width * Double(filter.pointPixelScale)).rounded()),
            Int((filter.contentRect.height * Double(filter.pointPixelScale)).rounded())
        )
    }

    private func answer(_ answer: Answer) {
        isAsking = false
        // macOS' menus offer nothing of ours; the choice counts all the same
        if !isAllowed { SCContentSharingPicker.shared.isActive = false }
        answered(answer)
        settle()
    }

    /// The number of the game's window if that is what you have chosen, or else nil. Should macOS not tell which window
    /// it is, one of the same size will do: in a wrong one there is nothing to recognise.
    static func window(_ chosen: [Int], _ size: CGSize, of game: pid_t, in list: Windows) -> Int? {
        guard let own = PicturePlace.window(of: game, in: list) else { return nil }
        return chosen.first.map { $0 == own.number }
            ?? (abs(size.width - own.frame.width) < 1 && abs(size.height - own.frame.height) < 1) ? own.number : nil
    }

    /// The numbers of all windows but the game's: macOS' chooser doesn't offer them. None when the game has no window,
    /// or there would be nothing to choose.
    static func others(of game: pid_t, in list: Windows) -> [Int] {
        guard let own = PicturePlace.window(of: game, in: list) else { return [] }
        return list.all.map(\.number).filter { $0 > 0 && $0 != own.number }
    }

    /// Whose window was chosen, for the log and for you.
    private static func owner(of chosen: [Int]) -> String {
        let window = chosen.first.flatMap { n in Windows.now(hidden: true).all.first { $0.number == n } }
        return window.flatMap { NSRunningApplication(processIdentifier: $0.owner)?.localizedName } ?? "?"
    }

    /// The choice does not count any more.
    func forget(_ why: String, _ how: Loss = .other) {
        guard choice != nil else { return }
        choice = nil
        settle()
        lost(why, how)
    }

    // MARK: looking

    /// `title`: how high the title bar over the game's picture is, in points.
    func look(_ on: Bool, below title: Double = 0) {
        if on, title != below {
            below = title
            queue.async { [self] in self.title = title }
        }
        isWanted = on
        settle()
    }

    /// Brings the stream in line with what is wanted, one step after the other: macOS doesn't like to be told to stop
    /// what is still starting. And a new size or pace that reaches macOS before the stream runs, or after its end,
    /// belongs to no choice of yours: then macOS asks for the Screen Recording permission.
    private func settle() {
        guard !isMoving else { return }
        guard let choice, isWanted, stream == nil || shown === choice.filter else {
            if let stream { stop(stream) }
            return
        }
        guard let stream else {
            start(choice.filter, choice.window)
            return
        }
        if given != (size.width, size.height, pause) {
            stream.updateConfiguration(configuration()) { error in
                if let error { Log.note("item names: macOS keeps the old size or pace, \(Sight.words(error))") }
            }
        }
    }

    private func start(_ filter: SCContentFilter, _ window: Int) {
        guard let now = PicturePlace.window(of: game, in: .now())?.number else { return }  // hidden for a moment
        guard now == window else {
            forget("the game has another window now")
            return
        }
        let stream = SCStream(filter: filter, configuration: configuration(), delegate: self)
        do { try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue) } catch {
            forget("macOS does not show the window, \(Sight.words(error))")
            return
        }
        self.stream = stream
        shown = filter
        isMoving = true
        looks += 1
        stream.startCapture { error in
            DispatchQueue.main.async { [self] in
                guard self.stream === stream else { return }  // it has ended already
                isMoving = false
                if let error {
                    Log.note(
                        "item names: look number \(looks) failed after a rest of \(Int(Date().timeIntervalSince(rested))) s"
                    )
                    ended(stream, error)
                } else {
                    settle()
                }
            }
        }
    }

    private func stop(_ stream: SCStream) {
        isMoving = true
        stream.stopCapture { _ in  // an error only means that it had ended already
            DispatchQueue.main.async { [self] in
                guard self.stream === stream else { return }
                isMoving = false
                self.stream = nil
                rested = Date()
                queue.async { [feed] in feed.clear() }  // after the last picture
                settle()
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        DispatchQueue.main.async { [self] in ended(stream, error) }
    }

    /// macOS has ended it, or you did in its menu. Whatever the reason was, we don't try again by ourselves. If it was
    /// just starting or stopping, macOS may never say how that went, for example when its service has crashed. So
    /// nothing waits for that any more, or no other stream would ever start.
    private func ended(_ stream: SCStream, _ error: Error) {
        guard stream === self.stream || stream === choice?.ear else { return }
        if stream === self.stream {
            self.stream = nil
            isMoving = false
            queue.async { [feed] in feed.clear() }
        }
        forget("macOS does not show the window any more, \(Sight.words(error))", Sight.loss(error))
    }

    static func loss(_ error: Error) -> Loss {
        let e = error as NSError
        return e.domain == SCStreamError.errorDomain && e.code == SCStreamError.Code.userStopped.rawValue
            ? .stopped : .other
    }

    private func configuration() -> SCStreamConfiguration {
        given = (size.width, size.height, pause)
        let how = SCStreamConfiguration()
        // each pixel as the game has drawn it
        how.width = size.width
        how.height = size.height
        how.captureResolution = .best
        how.scalesToFit = false
        // the game's own colours
        how.pixelFormat = kCVPixelFormatType_32BGRA
        how.colorSpaceName = CGColorSpace.sRGB
        how.showsCursor = false
        how.ignoreShadowsSingleWindow = true
        // twice as often as the game draws, so that none is left out
        how.minimumFrameInterval = CMTime(value: 1, timescale: pause > 0 ? CMTimeScale((1 / pause).rounded(.up)) : 120)
        how.queueDepth = 4  // one is read, one waits, and macOS needs two
        return how
    }

    /// The window has another size now.
    private func resize(_ width: Int, _ height: Int) {
        guard stream != nil, size != (width, height), (200...16384).contains(width), (200...16384).contains(height)
        else { return }
        size = (width, height)
        settle()
    }

    // MARK: the pictures, on the queue

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
            let info =
                (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first,
            let status = (info[.status] as? Int).flatMap(SCFrameStatus.init)
        else { return }
        if status == .idle { feed.same() }
        guard status == .complete || status == .started, let image = buffer.imageBuffer,
            let bounds = info[.contentRect], let content = CGRect(dictionaryRepresentation: bounds as! CFDictionary),
            let pixels = info[.scaleFactor] as? Double, let zoom = info[.contentScale] as? Double, zoom > 0
        else { return }
        // without a loss it would need so many
        let whole = (
            width: Int((content.width * pixels / zoom).rounded()),
            height: Int((content.height * pixels / zoom).rounded())
        )
        if abs(whole.width - CVPixelBufferGetWidth(image)) > 1 || abs(whole.height - CVPixelBufferGetHeight(image)) > 1
        {
            DispatchQueue.main.async { [self] in resize(whole.width, whole.height) }
        }
        guard abs(zoom - 1) < 0.001 else { return }  // smaller than it is. The next ones will be right
        let below = Int((title * pixels).rounded())
        let taken = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
        feed.put(
            Feed.Shot(
                image: image, x: Int((content.minX * pixels).rounded()),
                y: Int((content.minY * pixels).rounded()) + below, width: whole.width, height: whole.height - below,
                taken: UInt64(max(0, taken) * 1e9)))
    }

    private static func words(_ error: Error) -> String {
        let e = error as NSError
        return "\(e.domain) \(e.code): \(e.localizedDescription)"
    }
}

/// Whether the pointer is free. While you walk around, the game hides and holds it, and its lists are open only while
/// it is free. So the window needs to be looked at only then. Two signs, because each of them can fail: macOS says that
/// it is visible, or it moves.
struct FreePointer {
    private var place: NSPoint?, last = -Double.infinity
    private(set) var signs = (visible: 0, moved: 0, looks: 0)  // for the log

    /// Called several times a second. True until three seconds after the last sign.
    mutating func look(visible: Bool, at p: NSPoint, now: Double) -> Bool {
        // a pointer that is held can still tremble a little
        let moved = place.map { hypot(p.x - $0.x, p.y - $0.y) > 8 } ?? false
        if moved || place == nil { place = p }
        if visible || moved { last = now }
        signs.looks += 1
        if visible { signs.visible += 1 }
        if moved { signs.moved += 1 }
        return now - last < 3
    }

    /// Apple has nothing newer for this, and hides it from Swift. If a macOS comes without it, only the movement
    /// counts.
    static func isVisible() -> Bool { visible.map { $0() != 0 } ?? false }
    private static let visible = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGCursorIsVisible").map {
        unsafeBitCast($0, to: (@convention(c) () -> Int32).self)
    }
}
