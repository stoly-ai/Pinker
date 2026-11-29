import Foundation

/// 启动时注册正式快捷键。失败只记下来给诊断灯，不让应用退出。
/// M0 诊断只旁听同一次注册，不再抢同一组按键。
@MainActor
final class HotkeyHub {
    let manager: HotkeyManager
    private(set) var registered = false
    private(set) var statusText = "尚未注册"
    private var listeners: [UUID: (HotkeyManager.Shortcut, HotkeyManager.Edge) -> Void] = [:]

    init(manager: HotkeyManager = HotkeyManager()) {
        self.manager = manager
    }

    func registerForLaunch() {
        guard !manager.isRegistered else {
            registered = true
            statusText = "⌃⌥K 与 ⌃⌥Space 已注册"
            return
        }
        do {
            try manager.register()
            registered = true
            statusText = "⌃⌥K 与 ⌃⌥Space 已注册"
            manager.onEdge = { [weak self] shortcut, edge in
                guard let self else { return }
                for listener in self.listeners.values {
                    listener(shortcut, edge)
                }
            }
        } catch {
            registered = false
            statusText = error.localizedDescription ?? "快捷键注册失败"
        }
    }

    @discardableResult
    func addListener(_ body: @escaping (HotkeyManager.Shortcut, HotkeyManager.Edge) -> Void) -> UUID {
        let id = UUID()
        listeners[id] = body
        return id
    }

    func removeListener(_ id: UUID) {
        listeners.removeValue(forKey: id)
    }
}
