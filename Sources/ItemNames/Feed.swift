import CoreVideo
import Foundation

/// The way from the game's window (Sight.swift) to the recogniser. The newest picture waits here, and only the parts
/// that are wanted are taken out of it, made smaller. One thread puts pictures in, another one takes them out.
final class Feed {
    /// A picture of the window. The game's picture is a part of it, given in pixels. `taken`: when it was on the
    /// display, on the clock of `now`.
    struct Shot { var image: CVPixelBuffer, x = 0, y = 0, width: Int, height: Int, taken = Feed.now }

    /// Nanoseconds since the Mac started, as macOS counts them for pictures, too.
    static var now: UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    /// How many seconds may lie between two pictures has changed. Called on the thread that takes them out.
    var paced: (Double) -> Void = { _ in }
    /// The size of the game's picture in pixels, once there was one.
    private(set) var size: (width: Int, height: Int)?

    private let gate = NSCondition()
    // only behind the gate. `isSame`: the window still looks as in the last one
    private var fresh: Shot?, last: Shot?, isSame = false
    private var areas: [Area] = [], pause = 0.1, used: UInt64 = 0, number: UInt64 = 0
    private var view = Picture(width: 1280), store = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 0)
    deinit { store.deallocate() }

    // MARK: putting in

    func put(_ shot: Shot) {
        gate.withLock {
            fresh = shot
            isSame = false
            gate.signal()
        }
    }
    /// macOS says that nothing in the window has changed.
    func same() {
        gate.withLock {
            isSame = true
            gate.signal()
        }
    }
    /// Nobody looks at the window any more. What is still here is given back, because each picture takes up to 60 MB.
    func clear() {
        gate.withLock {
            fresh = nil
            last = nil
            isSame = false
        }
    }

    // MARK: taking out

    /// These parts are wanted from now on, at most one picture in `pause` seconds, 0 for every picture. Costs nothing
    /// when it is the same as before.
    func want(_ areas: [Area], pause: Double) {
        self.areas = areas
        if pause != self.pause {
            self.pause = pause
            paced(pause)
        }
    }

    /// Waits for the next picture, but not longer than `limit` seconds, and lends it out. The view is up to date in the
    /// areas of scale 1; the others come as details, in the order they were asked for, and what lies outside of the
    /// picture is cut off. When nothing in the window has changed, the last picture comes once more. False when there
    /// was none.
    func next(
        within limit: Double, _ use: (_ view: Picture, _ details: [Detail], _ number: UInt64, _ taken: UInt64) -> Void
    ) -> Bool {
        guard let shot = wait(limit), CVPixelBufferGetPixelFormatType(shot.image) == kCVPixelFormatType_32BGRA,
            shot.x >= 0, shot.y >= 0,
            shot.height >= 200, shot.width >= shot.height / 4, shot.width <= shot.height * 8,
            shot.x + shot.width <= CVPixelBufferGetWidth(shot.image),
            shot.y + shot.height <= CVPixelBufferGetHeight(shot.image),
            CVPixelBufferLockBaseAddress(shot.image, .readOnly) == kCVReturnSuccess
        else { return false }
        defer { CVPixelBufferUnlockBaseAddress(shot.image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(shot.image) else { return false }
        used = shot.taken
        number += 1
        size = (shot.width, shot.height)
        let across = Int((Double(shot.width) * 720 / Double(shot.height)).rounded())
        if across != view.width { view = Picture(width: across) }

        let row = CVPixelBufferGetBytesPerRow(shot.image)
        let corner = base + shot.y * row + shot.x * 4
        let unit = (x: Double(shot.width) / Double(across), y: Double(shot.height) / 720)  // pixels for one
        func copy(_ a: Area, to: UnsafeMutablePointer<UInt8>, _ toRow: Int) {
            let s = Double(a.scale)
            shrink(
                corner, row, Double(a.x) * unit.x, Double(a.y) * unit.y, unit.x / s, unit.y / s, to, toRow,
                Int32(a.w * a.scale), Int32(a.h * a.scale))
        }
        let parts = areas.map { a -> Area in
            let x = max(a.x, 0)
            let y = max(a.y, 0)
            let w = min(a.x + a.w, view.width) - x
            let h = min(a.y + a.h, view.height) - y
            return w > 0 && h > 0
                ? Area(x: x, y: y, w: w, h: h, scale: a.scale) : Area(x: x, y: y, w: 0, h: 0, scale: a.scale)
        }
        for a in parts where a.scale == 1 && a.w > 0 { copy(a, to: view.at(a.x, a.y), view.row) }

        let fine = parts.filter { $0.scale != 1 }
        let room = fine.reduce(4) { $0 + $1.w * $1.h * $1.scale * $1.scale * 4 }
        if room > store.count {
            store.deallocate()
            store = .allocate(capacity: room)
        }
        var at = 0
        let details = fine.map { a -> Detail in
            let to = store.baseAddress! + at
            let toRow = a.w * a.scale * 4
            if a.w > 0 { copy(a, to: to, toRow) }
            at += toRow * a.h * a.scale
            return Detail(area: a, row: toRow, pixels: UnsafePointer(to))
        }
        use(view, details, number, shot.taken)
        return true
    }

    private func wait(_ limit: Double) -> Shot? {
        let end = Date(timeIntervalSinceNow: limit)
        return gate.withLock {
            while true {
                var until = end
                if let shot = fresh {
                    // a little less than the whole pause, or every second one would come just too soon
                    let turn = used + UInt64(pause * 0.9e9)
                    let now = Feed.now
                    if max(shot.taken, now) >= turn {
                        fresh = nil
                        last = shot
                        isSame = false
                        return shot
                    }
                    until = min(end, Date(timeIntervalSinceNow: Double(turn - now) / 1e9))
                }
                if !gate.wait(until: until), until == end {
                    defer { isSame = false }
                    return isSame ? last : nil
                }
            }
        }
    }
}

extension Feed.Shot {
    /// For the tests: a picture as it could come from macOS, from one with `times` as few pixels in each direction
    /// (blue, green, red and an unused byte).
    init?(_ small: Data, width: Int, height: Int, times: Int = 1) {
        var made: CVPixelBuffer?
        guard small.count >= width * height * 4,
            CVPixelBufferCreate(nil, width * times, height * times, kCVPixelFormatType_32BGRA, nil, &made)
                == kCVReturnSuccess, let made, CVPixelBufferLockBaseAddress(made, []) == kCVReturnSuccess
        else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        guard let base = CVPixelBufferGetBaseAddress(made) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(made)
        small.withUnsafeBytes { from in
            for y in 0..<height * times {
                let line = (base + y * row).assumingMemoryBound(to: UInt32.self)
                let old = from.baseAddress! + y / times * width * 4
                for x in 0..<width * times {
                    line[x] = old.loadUnaligned(fromByteOffset: x / times * 4, as: UInt32.self)
                }
            }
        }
        self.init(image: made, width: width * times, height: height * times)
    }
}
