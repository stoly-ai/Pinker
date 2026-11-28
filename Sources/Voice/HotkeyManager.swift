import Carbon
import Foundation

@MainActor
final class HotkeyManager {
    enum Shortcut: UInt32, CaseIterable {
        case pushToTalk = 1
        case textInput = 2

        var keyCode: UInt32 { UInt32(self == .pushToTalk ? kVK_Space : kVK_ANSI_K) }
        var label: String { self == .pushToTalk ? "⌃⌥Space" : "⌃⌥K" }
    }

    enum Edge: Equatable {
        case pressed, released
    }

    enum RegistrationError: LocalizedError {
        case installation(OSStatus)
        case shortcut(Shortcut, OSStatus)

        var errorDescription: String? {
            switch self {
            case .installation(let status):
                return "无法安装快捷键监听（OSStatus \(status)）"
            case .shortcut(let shortcut, let status) where status == eventHotKeyExistsErr:
                return "\(shortcut.label) 已被占用（OSStatus \(status)）"
            case .shortcut(let shortcut, let status):
                return "\(shortcut.label) 注册失败（OSStatus \(status)）"
            }
        }
    }

    static let signature: OSType = 0x50585054 // PXPT
    private var handler: EventHandlerRef?
    private var registrations: [Shortcut: EventHotKeyRef] = [:]
    private var held: Set<Shortcut> = []
    var onEdge: ((Shortcut, Edge) -> Void)?

    var isRegistered: Bool { registrations.count == Shortcut.allCases.count }

    isolated deinit {
        unregister()
    }

    func register() throws {
        guard !isRegistered else { return }
        let types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let target = GetApplicationEventTarget()
        let status = InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            return MainActor.assumeIsolated {
                Unmanaged<HotkeyManager>.fromOpaque(context).takeUnretainedValue().handle(event)
            }
        }, types.count, types, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { throw RegistrationError.installation(status) }

        do {
            for shortcut in Shortcut.allCases {
                registrations[shortcut] = try Self.reserve(shortcut, id: shortcut.rawValue)
            }
        } catch {
            unregister()
            throw error
        }
    }

    func unregister() {
        for ref in registrations.values { UnregisterEventHotKey(ref) }
        registrations.removeAll()
        held.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    // Probe the OS registration path with a different ID while holding the same chord.
    func checkDuplicateRegistration(_ shortcut: Shortcut) throws -> OSStatus {
        guard registrations[shortcut] != nil else { throw RegistrationError.shortcut(shortcut, OSStatus(paramErr)) }
        do {
            let ref = try Self.reserve(shortcut, id: shortcut.rawValue + 100)
            return UnregisterEventHotKey(ref)
        } catch RegistrationError.shortcut(_, let status) {
            return status
        }
    }

    private static func reserve(_ shortcut: Shortcut, id: UInt32) throws -> EventHotKeyRef {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode, UInt32(controlKey | optionKey),
            EventHotKeyID(signature: signature, id: id),
            GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref
        )
        guard status == noErr, let ref else {
            throw RegistrationError.shortcut(shortcut, status == noErr ? OSStatus(paramErr) : status)
        }
        return ref
    }

    private func handle(_ event: EventRef) -> OSStatus {
        var id = EventHotKeyID()
        guard GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
            nil, MemoryLayout<EventHotKeyID>.size, nil, &id
        ) == noErr, id.signature == Self.signature, let shortcut = Shortcut(rawValue: id.id),
              registrations[shortcut] != nil else { return OSStatus(eventNotHandledErr) }

        if GetEventKind(event) == UInt32(kEventHotKeyPressed) {
            if held.insert(shortcut).inserted { onEdge?(shortcut, .pressed) }
        } else if held.remove(shortcut) != nil {
            onEdge?(shortcut, .released)
        }
        return noErr
    }
}
