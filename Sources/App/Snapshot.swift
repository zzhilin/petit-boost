import SwiftUI

/// Draws the panel into a picture without ever showing it.
enum Snapshot {
    typealias Sample = (name: String, report: Report, change: (Model) -> Void)

    private static func with(_ change: (inout Report) -> Void) -> Report {
        var r = Report()
        r.versions.newest = Known.gameVersion
        r.versions.checked = Date()
        change(&r)
        return r
    }

    /// Version 1.1.0 is installed, with these program files.
    private static func with(files: [Substring], _ change: (inout Report) -> Void = { _ in }) -> Report {
        with {
            $0.installed = "1.1.0"
            $0.versions.newest = "1.1.0"
            $0.findings.files = .init(
                key: "", version: "1.1.0",
                judgement: Judgement(files.compactMap(Program.init(line:)), known: Known.programs))
            change(&$0)
        }
    }

    /// Every state of the fixes.
    static let states: [Sample] = [
        ("ready", with { $0.petitMacRuns = true }),
        (
            "setup",
            with {
                $0.isSetUp = false
                $0.background = false
                $0.layer = .original
            }
        ),
        (
            "playing",
            with {
                $0.game = .on(fixed: true)
                $0.wineRuns = true
                $0.petitMacRuns = true
                $0.on[.timer] = false
            }
        ),
        (
            "starting",
            with {
                $0.game = .on(fixed: false)
                $0.starting = true
                $0.wineRuns = true
                $0.petitMacRuns = true
            }
        ),
        (
            "unfixed",
            with {
                $0.game = .on(fixed: false)
                $0.wineRuns = true
                $0.layer = .original
            }
        ),
        (
            "other",
            with {
                $0.game = .on(fixed: true)
                $0.wineRuns = true
                $0.layer = .outdated
            }
        ),
        (
            "closing",
            with {
                $0.layer = .original
                $0.wineRuns = true
            }
        ),
        ("replaced", with { $0.layer = .original }),
        ("update", with { $0.layer = .outdated }),
        (
            "unknown",
            with {
                $0.layer = .unknown
                $0.petitMac = "0.3.0"
            }
        ),
        ("paused", with { $0.paused = true }),
        ("helper", with { $0.background = false }),
        (
            "locked",
            with {
                $0.layer = .original
                $0.canWrite = false
            }
        ),
        ("unready", with { $0.layer = .absent }),
        (
            "missing",
            with {
                $0.layer = .absent
                $0.petitMac = nil
            }
        ),
        ("broken", with { $0.layer = .broken }),
        (
            "installing",
            with {
                $0.files = .installing
                $0.petitMacRuns = true
                $0.installed = nil
            }
        ),
        (
            "download-paused",
            with {
                $0.files = .paused
                $0.petitMacRuns = true
            }
        ),
        (
            "not-installed",
            with {
                $0.files = .notInstalled
                $0.petitMacRuns = true
                $0.installed = nil
            }
        ),
    ].map { sample in (sample.0, sample.1, { $0.isAlone = ["setup", "update"].contains(sample.0) }) }

    /// What else the panel can show.
    static let more: [Sample] =
        [
            (
                "new-game",
                with {
                    $0.versions.newest = "1.1.0"
                    $0.findings.others = Others(version: "1.1.0")
                }, { _ in }
            ),
            (
                "game-changed",
                with {
                    $0.installed = "1.1.0"
                    $0.versions.newest = "1.1.0"
                    $0.findings.files = .init(key: "", version: "1.1.0")
                }, { _ in }
            ),
            ("announced", with { $0.versions.announced = "1.1.0" }, { _ in }),
            ("may-not-start", with(files: ["UnityPlayer.dll | 1 1 - | mfc140u.dll"]), { $0.page = .news }),
            (
                "may-crash", with(files: ["GameAssembly.dll | 1 1 - | kernel32.dll!NewThing, kernel32.dll!OtherThing"]),
                { _ in }
            ),
            (
                "others",
                with {
                    $0.versions.newest = "1.1.0"
                    $0.findings.others = Others(version: "1.1.0", reports: [12, 14, 15], bad: 3, points: 4)
                }, { $0.page = .news }
            ),
            (
                "petit-mac-first",
                with {
                    $0.versions.newest = "1.1.0"
                    $0.findings.others = Others(version: "1.1.0", release: "0.2.6")
                }, { $0.page = .news }
            ),
            (
                "did-not-start",
                with {
                    $0.findings.sessions = [
                        Session(
                            seconds: 41, version: $0.installed, petitMac: $0.petitMac, stage: .draws, complaint: true)
                    ]
                }, { $0.page = .news }
            ),
            (
                "no-picture",
                with {
                    $0.findings.sessions = [
                        Session(seconds: 180, version: $0.installed, petitMac: $0.petitMac, stage: .image)
                    ]
                }, { $0.page = .news }
            ),
            (
                "slower",
                with {
                    $0.findings.fits = .init(seen: 12, usual: 41, made: 640, minutes: 5, library: "", written: Date())
                    $0.library = ""
                }, { $0.page = .news }
            ),
            (
                "parts-idle",
                with {
                    $0.findings.sessions = [
                        Session(seconds: 3000, petitMac: $0.petitMac, stage: .draws, idle: ["pointer", "timer"])
                    ]
                }, { $0.page = .news }
            ),
            (
                "petit-mac-alone",
                with {
                    $0.layer = .unknown
                    $0.petitMac = "0.3.0"
                }, { $0.page = .news }
            ),
            (
                "all-alone",
                with(
                    files: ["UnityPlayer.dll | 1 1 - | mfc140u.dll"],
                    {
                        $0.layer = .unknown
                        $0.petitMac = "0.3.0"
                    }), { $0.page = .news }
            ),
            ("blocked", with { _ in }, { $0.notificationsBlocked = true }),
            (
                "problem",
                with {
                    $0.layer = .original
                    $0.canWrite = false
                }, { $0.problem = "Petit Mac's folder is write-protected." }
            ),
            (
                "overlay",
                with {
                    $0.petitMacRuns = true
                    $0.overlay = true
                }, { _ in }
            ),
            (
                "overlay-waits",
                with {
                    $0.petitMacRuns = true
                    $0.game = .on(fixed: true)
                    $0.on[.smooth] = true
                    $0.overlay = true
                    $0.overlayWaits = true
                }, { _ in }
            ),
            (
                "behind",
                with {
                    $0.petitMacRuns = true
                    $0.game = .on(fixed: true)
                    $0.behind = true
                }, { _ in }
            ),
            (
                "names",
                with {
                    $0.petitMacRuns = true
                    $0.on[.names] = true
                    $0.onlyPointed = true
                    $0.amounts = 128
                }, { _ in }
            ),
            (
                "names-allowed",
                with {
                    $0.petitMacRuns = true
                    $0.on[.names] = true
                    $0.maySee = true
                    $0.amounts = 128
                }, { _ in }
            ),
            (
                "names-asked",
                with {
                    $0.petitMacRuns = true
                    $0.on[.names] = true
                    $0.askedToSee = true
                    $0.amounts = 128
                }, { _ in }
            ),
            (
                "names-wait",
                with {
                    $0.petitMacRuns = true
                    $0.game = .on(fixed: true)
                    $0.on[.names] = true
                    $0.namesWait = true
                }, { _ in }
            ),
            // everything at once, and two warnings. It has to fit on the MacBook's own display, where 1080 points are
            // left below the menu bar. Four warnings never did
            (
                "most",
                with {
                    $0.petitMacRuns = true
                    $0.game = .on(fixed: true)
                    $0.behind = true
                    $0.overlay = true
                    $0.overlayWaits = true
                    $0.on[.names] = true
                    $0.namesWait = true
                    $0.amounts = 3219
                    $0.findings.sessions = [
                        Session(seconds: 3000, petitMac: $0.petitMac, stage: .draws, idle: ["pointer", "timer"])
                    ]
                    $0.findings.fits = .init(seen: 12, usual: 41, made: 640, minutes: 5, library: "", written: Date())
                    $0.library = ""
                }, { $0.notificationsBlocked = true }
            ),
            (
                "stopping",
                with {
                    $0.game = .on(fixed: true)
                    $0.petitMacRuns = true
                }, { $0.page = .asking(.stopGame) }
            ),
            (
                "quitting",
                with {
                    $0.game = .on(fixed: true)
                    $0.petitMacRuns = true
                }, { $0.page = .asking(.quitPetitMac) }
            ),
            ("removing", with { $0.petitMacRuns = true }, { $0.page = .asking(.remove) }),
            (
                "working", with { $0.petitMacRuns = true },
                {
                    $0.page = .asking(.remove)
                    $0.working = true
                }
            ),
            (
                "gone", with { _ in },
                { $0.page = .gone("Petit Mac has its original file back. The app is in the Trash.") }
            ),
        ] + icon

    /// After the switch for the steady icon was used.
    private static let icon: [Sample] = [
        (
            "icon-new",
            with {
                $0.petitMacRuns = true
                $0.on[.icon] = true
            }, { $0.page = .icon(.new) }
        ),
        ("icon-later", with { $0.on[.icon] = true }, { $0.page = .icon(.later) }),
        (
            "icon-missing",
            with {
                $0.petitMacRuns = true
                $0.on[.icon] = true
            }, { $0.page = .icon(.missing) }
        ),
        ("icon-off", with { $0.petitMacRuns = true }, { $0.page = .icon(.off) }),
        (
            "icon-gone", with { _ in },
            { $0.page = .gone("Petit Mac has its original file back. The app is in the Trash. " + IconHint.farewell) }
        ),
    ]

    static func model(_ sample: Sample, _ places: Places) -> Model {
        let m = Model(places, report: sample.report)
        sample.change(m)
        return m
    }

    /// Looks the way it does when it has the keyboard.
    private final class ActiveWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        @objc func hasKeyAppearance() -> Bool { true }
        @objc func hasMainAppearance() -> Bool { true }
        @objc func _hasActiveAppearance() -> Bool { true }
    }

    static func write(_ model: Model, to file: String) throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let view = NSHostingView(rootView: Panel(model: model).environment(\.controlActiveState, .key))
        let window = ActiveWindow(
            contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: [.borderless], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = view
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        let size = view.bounds.size  // only now the switches have their real height
        guard
            let picture = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { throw Trouble("The panel could not be drawn.") }
        picture.size = size
        window.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: picture) }
        guard !window.isVisible, let png = picture.representation(using: .png, properties: [:]) else {
            throw Trouble("The panel could not be drawn.")
        }
        try png.write(to: URL(fileURLWithPath: file))
    }
}
