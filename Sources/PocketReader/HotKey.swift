import Carbon.HIToolbox
import Foundation

/// A system-wide shortcut through Carbon `RegisterEventHotKey`.
/// It needs no Accessibility permission and the key press is not passed on to the front app.
final class HotKey {
    private var ref: EventHotKeyRef?
    private static var handlerInstalled = false
    private let action: () -> Void
    private static var instances: [UInt32: HotKey] = [:]
    private static var nextID: UInt32 = 1
    private let id: UInt32

    /// keyCode: a `kVK_*` value. modifiers: Carbon flags such as `optionKey`.
    init?(keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        self.action = action
        self.id = HotKey.nextID
        HotKey.nextID += 1

        guard HotKey.installHandlerOnce() else { return nil }

        let hkID = EventHotKeyID(signature: OSType(0x504B5244) /* PKRD */, id: id)
        let reg = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hkID, GetApplicationEventTarget(), 0, &ref)
        guard reg == noErr else {
            Log.info("hotkey: RegisterEventHotKey failed \(reg)")
            return nil
        }
        HotKey.instances[id] = self
    }

    /// One Carbon handler serves every HotKey; it looks the instance up by id.
    private static func installHandlerOnce() -> Bool {
        if handlerInstalled { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hkID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            if let hk = HotKey.instances[hkID.id] { DispatchQueue.main.async { hk.action() } }
            return noErr
        }, 1, &spec, nil, nil)
        handlerInstalled = status == noErr
        return handlerInstalled
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        HotKey.instances[id] = nil
    }
}
