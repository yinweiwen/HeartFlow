import Carbon
import Foundation

/// Registers system-wide global hotkeys using Carbon RegisterEventHotKey (no Input Monitoring permission needed).
/// - Control + Option + S: Capture active workspace context
/// - Control + Option + 1..9: Jump directly to session #1..#9
@MainActor
final class HotkeyManager {
    static let shared = HotkeyManager()

    var onCaptureTriggered: (() -> Void)?
    var onJumpToIndex: ((Int) -> Void)?

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []

    private let signature: OSType = 0x584C4955 // 'XLIU'

    private init() {}

    func registerDefaults() {
        unregisterAll()

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData -> OSStatus in
                guard let eventRef, let userData else { return noErr }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr else { return err }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    manager.handleHotKey(id: hotKeyID.id)
                }
                return noErr
            },
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
        guard status == noErr else { return }

        let modifiers = UInt32(controlKey | optionKey)

        // ID 100 -> ⌃⌥S (Capture)
        registerKey(keyCode: UInt32(kVK_ANSI_S), modifiers: modifiers, id: 100)

        // IDs 1..9 -> ⌃⌥1 .. ⌃⌥9 (Switch to session)
        let digitKeyCodes: [Int] = [
            kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3,
            kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6,
            kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9
        ]
        for (idx, code) in digitKeyCodes.enumerated() {
            registerKey(keyCode: UInt32(code), modifiers: modifiers, id: UInt32(idx + 1))
        }
    }

    private func registerKey(keyCode: UInt32, modifiers: UInt32, id: UInt32) {
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: signature, id: id)
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            hotKeyRefs.append(ref)
        }
    }

    private func handleHotKey(id: UInt32) {
        if id == 100 {
            onCaptureTriggered?()
        } else if id >= 1 && id <= 9 {
            onJumpToIndex?(Int(id - 1))
        }
    }

    func unregisterAll() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }
}
