import AppKit
import SwiftUI

struct M0DesktopVoiceMenu: View {
    @Bindable var probe: M0DesktopVoiceController

    var body: some View {
        Button(probe.overlayVisible ? "隐藏桌宠悬浮窗" : "显示桌宠悬浮窗") { probe.toggleOverlay() }
            .disabled(probe.suspended)
        Toggle("试验录屏避让（sharingType）", isOn: $probe.captureExclusion)
        Button("打开中文输入面板") { probe.showInput() }
            .disabled(probe.suspended)

        Divider()
        Button(probe.hotkeysEnabled ? "停止快捷键验证" : "开始快捷键验证并检查冲突") {
            probe.toggleHotkeys()
        }
        Text(probe.hotkeyStatus)
        Text(probe.inputStatus)

        Divider()
        Button("播放短测试音并检查音频进程") { Task { await probe.checkAudio() } }
            .disabled(probe.checkingAudio)
        Text(probe.audioStatus)

        Divider()
        Button("查看辅助功能权限") { probe.refreshPermissions() }
        Text(probe.permissionStatus)
    }
}

@MainActor
@Observable
final class M0DesktopVoiceController {
    @ObservationIgnored private lazy var overlay = PetOverlayPanel()
    @ObservationIgnored private lazy var input = BubbleHUDPanel { [weak self] text in
        self?.inputStatus = "已提交 \(text.count) 个字符"
    }
    private let hotkeys = HotkeyManager()
    private let sharedHotkeys: HotkeyHub?
    private var diagnosticListener: UUID?

    init(sharedHotkeys: HotkeyHub? = nil) {
        self.sharedHotkeys = sharedHotkeys
    }
    private var textPresses = 0
    private var duplicateStatus = ""
    private(set) var overlayVisible = false
    private(set) var suspended = false
    private(set) var hotkeysEnabled = false
    private(set) var hotkeyStatus = "快捷键验证未启动"
    private(set) var inputStatus = "等待输入"
    private(set) var audioStatus = "等待测试音验证"
    private(set) var permissionStatus = "等待权限检查"
    private(set) var checkingAudio = false

    var captureExclusion = false {
        didSet { overlay = overlay.applyingCaptureExclusion(captureExclusion) }
    }

    func toggleOverlay() {
        guard !suspended else { return }
        overlayVisible.toggle()
        if overlayVisible {
            overlay.orderFrontRegardless()
        } else {
            overlay.orderOut(nil)
        }
    }

    func showInput() {
        guard !suspended else { return }
        input.present(above: overlay)
    }

    func setSuspended(_ suspended: Bool) {
        guard self.suspended != suspended else { return }
        self.suspended = suspended
        guard suspended else { return }
        if overlayVisible {
            overlay.orderOut(nil)
            overlayVisible = false
        }
        input.dismiss()
    }

    func toggleHotkeys() {
        if let sharedHotkeys {
            if let diagnosticListener {
                sharedHotkeys.removeListener(diagnosticListener)
                self.diagnosticListener = nil
                hotkeysEnabled = false
                hotkeyStatus = "诊断计数已停止 · 正式快捷键仍为：\(sharedHotkeys.statusText)"
                return
            }
            textPresses = 0
            duplicateStatus = "与正式快捷键共用同一次注册"
            diagnosticListener = sharedHotkeys.addListener { [weak self] shortcut, edge in
                self?.handle(shortcut, edge)
            }
            hotkeysEnabled = true
            hotkeyStatus = "正在计数正式快捷键 · \(sharedHotkeys.statusText)"
            return
        }
        if hotkeysEnabled {
            hotkeys.unregister()
            hotkeysEnabled = false
            hotkeyStatus = "已注销 · " + hotkeyCounts
            return
        }
        do {
            try hotkeys.register()
            textPresses = 0
            duplicateStatus = try HotkeyManager.Shortcut.allCases.map { shortcut in
                "\(shortcut.label) 重复注册状态 \(try hotkeys.checkDuplicateRegistration(shortcut))"
            }.joined(separator: " · ")
            hotkeys.onEdge = { [weak self] shortcut, edge in self?.handle(shortcut, edge) }
            hotkeysEnabled = true
            hotkeyStatus = hotkeyCounts
        } catch {
            hotkeys.unregister()
            hotkeyStatus = error.localizedDescription
        }
    }

    private var hotkeyCounts: String {
        "K 按下 \(textPresses) · " + duplicateStatus
    }

    private func handle(_ shortcut: HotkeyManager.Shortcut, _ edge: HotkeyManager.Edge) {
        if shortcut == .textInput, edge == .pressed {
            textPresses += 1
            showInput()
        }
        hotkeyStatus = hotkeyCounts
    }

    func checkAudio() async {
        guard !checkingAudio else { return }
        guard #available(macOS 14.2, *) else {
            audioStatus = "音频进程查询需要 macOS 14.2+"
            return
        }
        checkingAudio = true
        audioStatus = "正在检查测试音…"
        defer { checkingAudio = false }
        do {
            let result = try await AudioProcessProbe.checkPlayback()
            let states = [result.before, result.during, result.after].map { $0.ownOutputActive ? "有" : "无" }
            audioStatus = "本进程输出 \(states.joined(separator: " → ")) · 播放时读取 \(result.during.processCount) 个对象"
        } catch {
            audioStatus = error.localizedDescription
        }
    }

    func refreshPermissions() {
        permissionStatus = AXIsProcessTrusted() ? "辅助功能已授权" : "辅助功能未授权"
    }
}
