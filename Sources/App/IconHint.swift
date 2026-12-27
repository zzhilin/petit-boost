import SwiftUI

/// What the panel says after you have used the switch "Steady menu bar icon". Hiding Petit Mac's own icon is something
/// only you can do, in System Settings, and nobody shall end up without any icon by surprise.
enum IconHint: Equatable {
    case new  // our icon is there, Petit Mac's can go
    case later  // our icon comes with Petit Mac, which is not open
    case missing  // macOS does not show our icon, or doesn't tell where
    case off  // our icon is gone, so Petit Mac's has to be there

    /// Turned on. Which of these it is can still change.
    var isOn: Bool { self != .off }

    var title: String {
        switch self {
        case .new: "This is your new icon"
        case .later: "The new icon comes with Petit Mac"
        case .missing: "The new icon can't be found"
        case .off: "Is Petit Mac's icon there?"
        }
    }

    var text: String {
        switch self {
        case .new:
            "Now hide the old one: in System Settings > Menu Bar, turn off Petit Mac under \"Allow in the Menu Bar\". Don't drag it away, that would quit Petit Mac."
        case .later:
            "Open Petit Mac, and you will see two icons. Then hide the old one: in System Settings > Menu Bar, turn off Petit Mac under \"Allow in the Menu Bar\"."
        case .missing:
            "Keep Petit Mac's icon for now. In System Settings > Menu Bar, Petit Boost has to be on under \"Allow in the Menu Bar\". If it is, there may be no room left up there."
        case .off:
            "The steady icon is gone. If you had hidden Petit Mac's own one, turn Petit Mac on again in System Settings > Menu Bar, under \"Allow in the Menu Bar\"."
        }
    }

    /// The last words, when Petit Boost is removed while its icon was in use.
    static let farewell =
        "The steady icon is gone, too. If you had hidden Petit Mac's own one, turn Petit Mac on again in System Settings > Menu Bar."

    /// The page of System Settings where icons are hidden.
    static func openSettings(_ places: Places) {
        guard !places.practice,
            let page = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")
        else { return }
        NSWorkspace.shared.open(page)
    }

    /// The page of our panel.
    struct Words: View {
        let hint: IconHint, model: Model

        var body: some View {
            Text(hint.title).font(.callout.weight(.semibold))
            Text(hint.text).font(.caption).foregroundStyle(Look.soft).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("System Settings…") { IconHint.openSettings(model.places) }.buttonStyle(
                    GoldButton(fill: Look.line.opacity(0.7), ink: Look.ink))
                Button("Got It") { model.owner?.close() }.buttonStyle(GoldButton()).keyboardShortcut(.defaultAction)
            }
        }
    }
}
