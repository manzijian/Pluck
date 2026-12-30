import Foundation
import Carbon.HIToolbox

@MainActor
final class HotKeyManager {
    enum HotKeyAction: UInt32 {
        case togglePanel = 1
        case startScreenshot = 2
    }

    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var callbacks: [UInt32: @MainActor () -> Void] = [:]
    private var eventHandlerRef: EventHandlerRef?
    private static var activeManager: HotKeyManager?

    init() {
        Self.activeManager = self
        installHandler()
    }

    func register(action: HotKeyAction, keyCode: UInt32, modifiers: UInt32, handler: @escaping @MainActor () -> Void) {
        unregister(action: action)
        callbacks[action.rawValue] = handler
        let hotKeyID = EventHotKeyID(signature: OSType(0x5A4A5054), id: action.rawValue)
        var ref: EventHotKeyRef?
        RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if let ref {
            hotKeyRefs[action.rawValue] = ref
        }
    }

    func unregister(action: HotKeyAction) {
        if let ref = hotKeyRefs.removeValue(forKey: action.rawValue) {
            UnregisterEventHotKey(ref)
        }
    }

    private func handleEvent(id: UInt32) {
        callbacks[id]?()
    }

    private func installHandler() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                if status == noErr {
                    let id = hotKeyID.id
                    Task { @MainActor in
                        HotKeyManager.activeManager?.handleEvent(id: id)
                    }
                }
                return noErr
            },
            1,
            &eventSpec,
            nil,
            &eventHandlerRef
        )
    }
}
