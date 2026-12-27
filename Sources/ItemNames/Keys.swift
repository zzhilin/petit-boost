import Carbon.HIToolbox
import Foundation

/// The keys that belong to the item names, taken from macOS only while the game is in front. Main thread only.
///
/// macOS tells us only when one of exactly these is pressed, so no permission is needed. Several programs may have the
/// same key, and when a program ends, however it ends, macOS takes its keys back by itself (both says Apple in
/// CarbonEvents.h). The keys and their meaning are those of PetitLabels.
final class Keys {
    enum Key: UInt32, CaseIterable {
        case pause = 1
        case only, search  // Control-Option-N, Control-Option-H, Control-F
        var code: Int {
            switch self {
            case .pause: return kVK_ANSI_N
            case .only: return kVK_ANSI_H
            case .search: return kVK_ANSI_F
            }
        }
        var held: Int { self == .search ? controlKey : controlKey | optionKey }
    }
    var pressed: (Key) -> Void = { _ in }
    private var ours: [Key: EventHotKeyRef] = [:], listener: EventHandlerRef?

    /// Exactly these are ours from now on. In every other app all keys do what they always did.
    func take(_ keys: Set<Key>) {
        for (key, taken) in ours where !keys.contains(key) {
            UnregisterEventHotKey(taken)
            ours[key] = nil
        }
        for key in keys where ours[key] == nil {
            if listener == nil { listen() }
            var taken: EventHotKeyRef?
            // "PBNM"
            RegisterEventHotKey(
                UInt32(key.code), UInt32(key.held), EventHotKeyID(signature: 0x5042_4e4d, id: key.rawValue),
                GetApplicationEventTarget(), 0, &taken)
            ours[key] = taken
        }
    }

    private func listen() {
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, me in
                var id = EventHotKeyID()
                guard let me,
                    GetEventParameter(
                        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                        MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                    let key = Key(rawValue: id.id)
                else { return OSStatus(eventNotHandledErr) }
                Unmanaged<Keys>.fromOpaque(me).takeUnretainedValue().pressed(key)
                return noErr
            }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &listener)
    }

    deinit {
        take([])
        if let listener { RemoveEventHandler(listener) }
    }
}
