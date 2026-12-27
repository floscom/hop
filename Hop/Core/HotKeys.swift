import AppKit
import Carbon.HIToolbox

/// System-wide hot keys via Carbon (no Accessibility permission needed).
/// Hop registers ⌘T only while Safari or Hop is frontmost, so other apps keep their own ⌘T.
@MainActor
final class HotKeys {
    static let shared = HotKeys()

    struct Combo: Hashable {
        let keyCode: UInt32
        let modifiers: UInt32
    }

    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var combos: [UInt32: Combo] = [:]
    private var nextID: UInt32 = 1
    private var installed = false

    /// Defines a hot key; it does nothing until `setEnabled(true)`.
    @discardableResult
    func define(_ combo: Combo, handler: @escaping () -> Void) -> UInt32 {
        installHandler()
        let id = nextID; nextID += 1
        handlers[id] = handler
        combos[id] = combo
        return id
    }

    func setEnabled(_ enabled: Bool) {
        for id in combos.keys { setEnabled(enabled, id: id) }
    }

    func setEnabled(_ enabled: Bool, id: UInt32) {
        if enabled {
            guard refs[id] == nil, let combo = combos[id] else { return }
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: OSType(0x484F5021), id: id) // 'HOP!'
            if RegisterEventHotKey(combo.keyCode, combo.modifiers, hkID, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
                refs[id] = ref
            }
        } else if let ref = refs.removeValue(forKey: id) {
            UnregisterEventHotKey(ref)
        }
    }

    fileprivate func fire(_ id: UInt32) { handlers[id]?() }

    private func installHandler() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hkID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            guard status == noErr else { return status }
            let id = hkID.id
            DispatchQueue.main.async { MainActor.assumeIsolated { HotKeys.shared.fire(id) } }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

extension HotKeys.Combo {
    static let commandT = HotKeys.Combo(keyCode: UInt32(kVK_ANSI_T), modifiers: UInt32(cmdKey))
    static let optionCommandS = HotKeys.Combo(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(cmdKey | optionKey))
}
