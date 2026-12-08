import Carbon.HIToolbox
import Foundation

@MainActor
protocol HotKeyRegistering: AnyObject {
    @discardableResult
    func register(pluginID: String, hotkey: PluginHotkey, handler: @escaping @MainActor () -> Void) -> Bool
    func unregister(pluginID: String)
    func unregisterAll()
}

/// 基于 Carbon RegisterEventHotKey 的全局快捷键注册中心，无需辅助功能权限。
@MainActor
final class CarbonHotKeyCenter: HotKeyRegistering {
    private static let signature: OSType = 0x5050504C // "PPPL"

    private struct Entry {
        let numericID: UInt32
        let ref: EventHotKeyRef
        let handler: @MainActor () -> Void
    }

    private final class CleanupBox: @unchecked Sendable {
        var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
        var eventHandlerRef: EventHandlerRef?

        deinit {
            for ref in hotKeyRefs.values {
                UnregisterEventHotKey(ref)
            }
            if let eventHandlerRef {
                RemoveEventHandler(eventHandlerRef)
            }
        }
    }

    private var entriesByPlugin: [String: Entry] = [:]
    private var pluginByNumericID: [UInt32: String] = [:]
    private var nextNumericID: UInt32 = 1
    private let cleanupBox = CleanupBox()

    init() {
        installHandlerIfNeeded()
    }

    @discardableResult
    func register(pluginID: String, hotkey: PluginHotkey, handler: @escaping @MainActor () -> Void) -> Bool {
        unregister(pluginID: pluginID)
        installHandlerIfNeeded()

        let numericID = nextNumericID
        nextNumericID &+= 1
        if nextNumericID == 0 { nextNumericID = 1 }

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: numericID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            hotkey.keyCode,
            hotkey.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else { return false }

        entriesByPlugin[pluginID] = Entry(numericID: numericID, ref: ref, handler: handler)
        pluginByNumericID[numericID] = pluginID
        cleanupBox.hotKeyRefs[numericID] = ref
        return true
    }

    func unregister(pluginID: String) {
        guard let entry = entriesByPlugin.removeValue(forKey: pluginID) else { return }
        pluginByNumericID.removeValue(forKey: entry.numericID)
        cleanupBox.hotKeyRefs.removeValue(forKey: entry.numericID)
        UnregisterEventHotKey(entry.ref)
    }

    func unregisterAll() {
        for entry in entriesByPlugin.values {
            UnregisterEventHotKey(entry.ref)
        }
        entriesByPlugin.removeAll()
        pluginByNumericID.removeAll()
        cleanupBox.hotKeyRefs.removeAll()
    }

    private func installHandlerIfNeeded() {
        guard cleanupBox.eventHandlerRef == nil else { return }
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        var handlerRef: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData in
                guard let eventRef, let userData else { return OSStatus(eventNotHandledErr) }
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
                guard err == noErr, hotKeyID.signature == CarbonHotKeyCenter.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let center = Unmanaged<CarbonHotKeyCenter>.fromOpaque(userData).takeUnretainedValue()
                let id = hotKeyID.id
                Task { @MainActor in
                    center.dispatch(numericID: id)
                }
                return noErr
            },
            1,
            &eventSpec,
            userData,
            &handlerRef
        )
        if status == noErr {
            cleanupBox.eventHandlerRef = handlerRef
        }
    }

    private func dispatch(numericID: UInt32) {
        guard let pluginID = pluginByNumericID[numericID],
              let entry = entriesByPlugin[pluginID] else { return }
        entry.handler()
    }
}
