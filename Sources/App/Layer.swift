import Foundation

/// Petit Mac's graphics layer is one file, winemetal.so, which Wine loads into the game. Our library takes that name
/// and loads the original, kept next to it as winemetal_real.so. This part puts the pair in place, checks it, repairs
/// it and takes it apart again.
///
/// Rules: nothing is touched while the game or anything else from Petit Mac's Wine runs. Files are only ever exchanged
/// in one step, so a power cut leaves either the old or the new state. The original is checked before our library goes
/// in front of it, and a second copy is kept in our own folder. A version we don't know is left alone.
///
/// Petit Mac only looks whether there is a file called winemetal.so, not what is in it. So if the original should ever
/// be lost with all copies, the useless rest is taken out: Petit Mac then notices and installs its files again.
struct Layer {
    static let front = "winemetal.so", kept = "winemetal_real.so"
    private static let newFront = ".petitboost-new", newKept = ".petitboost-original"
    private static let oldSwitches = ["petit_boost.off", "petit_boost.timeonly"]  // from before there was an app

    let places: Places
    var known: Original
    var playing: () -> Bool  // true while the game or its Wine runs
    var library: () throws -> (data: Data, sha256: String)
    var step: (String) throws -> Void = { _ in }  // tests stop here to act out a power cut

    init(_ places: Places) {
        self.places = places
        known = places.practice ? Known.practiceOriginal(places.home) ?? Known.original : Known.original
        playing = { !Playing(places).isIdle }
        library = {
            guard let p = Package.current else { throw Trouble("Petit Boost must be started from its app.") }
            return try p.library()
        }
    }

    /// What a file turned out to be.
    enum Kind: Equatable {
        case none
        case original  // Petit Mac's file, the version we know
        case ours(String)  // our library, with its checksum
        case damaged  // a library with parts missing
        case other  // anything else: not ours, not the version we know
    }

    enum State: Equatable {
        case absent  // Petit Mac has not installed its graphics layer
        case original  // only Petit Mac's own file, a version we know
        case boosted  // our library is in place, with the checked original next to it
        case outdated  // the same, but our library is from another build
        case repairable  // something is missing or damaged, and we have what it takes to repair it
        case broken  // something is missing or damaged, and we don't
        case unknown  // Petit Mac has a version we don't know
    }

    enum Outcome: Equatable {
        case fine, added, updated, repaired, restored
        case absent, unknown, waiting
        // there was no intact original anywhere; the rest was taken out for Petit Mac to install again
        case lost
    }

    // MARK: looking

    private func kind(_ name: String, in folder: Folder) -> Kind {
        guard let i = folder.info(name) else { return .none }
        guard i.isFile else { return .other }
        if i.size == known.size, folder.sha256(name) == known.sha256 { return .original }
        switch folder.reading(name, { examineLibrary($0, size: i.size) }) {
        case .damaged: return .damaged
        case .whole(let loads) where loads.contains { $0.hasSuffix("/" + Layer.kept) }:
            return folder.sha256(name).map(Kind.ours) ?? .other
        default: return .other
        }
    }

    /// True when the file in front is none of our business: a version we don't know, or a damaged one that we have
    /// nothing to do with and can't replace.
    private func isForeign(_ front: Kind, _ kept: Kind) -> Bool {
        front == .other || (front == .damaged && kept == .none && goodSpare() == nil)
    }

    /// Our second copy of the original, if it is intact and belongs to the graphics layer Petit Mac has right now.
    private func goodSpare() -> Folder? {
        guard let folder = Folder(places.spare), kind(Layer.front, in: folder) == .original else { return nil }
        let version = (try? String(contentsOfFile: places.layerVersion, encoding: .utf8))?.trimmingCharacters(
            in: .whitespacesAndNewlines)
        return version == known.version ? folder : nil
    }

    func state() -> State {
        guard let folder = Folder(places.layer) else { return .absent }
        let front = kind(Layer.front, in: folder)
        let kept = kind(Layer.kept, in: folder)
        if isForeign(front, kept) { return .unknown }
        switch front {
        case .original: return .original
        case .ours(let sum) where kept == .original: return sum == (try? library().sha256) ? .boosted : .outdated
        case .none where kept == .none: return .absent
        case .ours, .none, .damaged, .other:
            if kept == .original || goodSpare() != nil { return .repairable }
            return kept == .other ? .unknown : .broken
        }
    }

    /// False when Petit Mac's folder is write-protected.
    var isWritable: Bool { Folder(places.layer)?.isWritable ?? true }

    // MARK: putting in place

    /// Puts our library in place, or puts it right again.
    @discardableResult func install() throws -> Outcome {
        let ours = try library()
        guard let folder = Folder(places.layer) else { return .absent }
        if playing() { return .waiting }
        tidy(folder)
        let front = kind(Layer.front, in: folder)
        let kept = kind(Layer.kept, in: folder)
        let before = folder.info(Layer.front)
        if isForeign(front, kept) { return .unknown }
        if front == .none, kept == .none { return .absent }  // nothing there at all: that is for Petit Mac to fix

        // First the original: checked, and safely in its place.
        if kept != .original {
            if front == .original {
                try folder.copy(Layer.front, to: folder, as: Layer.newKept)
            } else if let spare = goodSpare() {
                try spare.copy(Layer.front, to: folder, as: Layer.newKept)
            } else if kept == .other {  // the original of a newer version, put there by a newer Petit Boost
                if case .ours = front {} else { try folder.move(Layer.kept, onto: Layer.front) }
                return .unknown
            } else {
                return takeOut(folder)
            }
            try step("original copied")
            guard folder.sha256(Layer.newKept) == known.sha256 else {
                folder.remove(Layer.newKept)
                throw Trouble("Copying Petit Mac's graphics file did not work. Nothing was changed.")
            }
            try folder.move(Layer.newKept, onto: Layer.kept)
            try step("original kept")
        }
        keepSpare(folder)
        try step("second copy kept")

        // Then our library in front of it.
        if front == .ours(ours.sha256) { return kept == .original ? .fine : .repaired }
        try folder.write(ours.data, as: Layer.newFront, mode: 0o755)
        try step("library written")
        guard folder.sha256(Layer.newFront) == ours.sha256 else {
            folder.remove(Layer.newFront)
            throw Trouble("Writing to \(tilde(folder.path)) did not work. Nothing was changed.")
        }
        // the game was started just now
        if playing() {
            folder.remove(Layer.newFront)
            return .waiting
        }
        if let before {
            try folder.swap(Layer.newFront, Layer.front)
            try step("library exchanged")
            // What came out must be what we looked at. If somebody changed it in between, their file goes back.
            guard let out = folder.info(Layer.newFront), out.isSame(as: before) else {
                try folder.swap(Layer.newFront, Layer.front)
                folder.remove(Layer.newFront)
                throw Trouble("Petit Mac was changing the same file. Petit Boost will try again.")
            }
            folder.remove(Layer.newFront)
        } else {
            try folder.move(Layer.newFront, toFree: Layer.front)
        }
        Layer.oldSwitches.forEach { folder.remove($0) }
        switch front {
        case .original: return .added
        case .ours: return kept == .original ? .updated : .repaired
        default: return .repaired
        }
    }

    // MARK: taking away

    /// Puts Petit Mac's own file back, exactly as it was.
    @discardableResult func remove() throws -> Outcome {
        guard let folder = Folder(places.layer) else { return .absent }
        if playing() { return .waiting }
        tidy(folder)
        let front = kind(Layer.front, in: folder)
        let kept = kind(Layer.kept, in: folder)
        var result = Outcome.restored
        switch front {
        case .original:
            folder.remove(Layer.kept)
            result = .fine
        case _ where isForeign(front, kept):
            if kept == .original { folder.remove(Layer.kept) }
            result = .unknown
        case .none where kept == .none:
            result = .absent
        case .ours, .damaged, .none, .other:
            if kept == .original {
                try folder.move(Layer.kept, onto: Layer.front)
            } else if let spare = goodSpare() {
                try spare.copy(Layer.front, to: folder, as: Layer.newKept)
                try step("original copied")
                guard folder.sha256(Layer.newKept) == known.sha256 else {
                    folder.remove(Layer.newKept)
                    throw Trouble("Copying Petit Mac's graphics file did not work. Nothing was changed.")
                }
                try folder.move(Layer.newKept, onto: Layer.front)
                folder.remove(Layer.kept)
            } else if kept == .other {  // not the version we know, but it is what Petit Mac had
                try folder.move(Layer.kept, onto: Layer.front)
                break
            } else {
                result = takeOut(folder)
                break
            }
            guard folder.sha256(Layer.front) == known.sha256 else {
                throw Trouble("Petit Mac's own graphics file could not be put back.")
            }
        }
        Layer.oldSwitches.forEach { folder.remove($0) }
        folder.sync()
        return result
    }

    // MARK: helpers

    private func takeOut(_ folder: Folder) -> Outcome {
        folder.remove(Layer.front)
        folder.remove(Layer.kept)
        folder.sync()
        return .lost
    }

    /// Clears what an interrupted run left behind.
    private func tidy(_ folder: Folder) {
        folder.remove(Layer.newFront)
        folder.remove(Layer.newKept)
    }

    /// Keeps a second copy of the original in our own folder. Useful to have, but not worth stopping for.
    private func keepSpare(_ folder: Folder) {
        do {
            try makeFolder(places.spare)
            guard let spare = Folder(places.spare) else { return }
            spare.remove(Layer.newKept)
            if kind(Layer.front, in: spare) == .original { return }
            try folder.copy(Layer.kept, to: spare, as: Layer.newKept)
            guard spare.sha256(Layer.newKept) == known.sha256 else {
                spare.remove(Layer.newKept)
                return
            }
            try spare.move(Layer.newKept, onto: Layer.front)
        } catch { Log.note("second copy of the original: \(error)") }
    }
}
