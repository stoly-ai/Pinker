import AppKit
import AVFoundation
import Speech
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
        Button("检查中文离线识别") { Task { await probe.checkSpeech() } }
            .disabled(probe.checkingSpeech)
        ForEach(probe.speechStatus, id: \.self) { Text($0) }
        Button("播放短测试音并检查音频进程") { Task { await probe.checkAudio() } }
            .disabled(probe.checkingAudio)
        Text(probe.audioStatus)

        Divider()
        Button("查看辅助功能和麦克风权限") { probe.refreshPermissions() }
        Button("请求麦克风权限（签名手测）") { Task { await probe.requestMicrophone() } }
        Button("请求旧版语音识别权限") { Task { await probe.requestLegacySpeech() } }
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
    private var presses = 0
    private var releases = 0
    private var textPresses = 0
    private var duplicateStatus = ""
    private(set) var overlayVisible = false
    private(set) var suspended = false
    private(set) var hotkeysEnabled = false
    private(set) var hotkeyStatus = "快捷键验证未启动"
    private(set) var inputStatus = "等待输入"
    private(set) var speechStatus: [String] = []
    private(set) var audioStatus = "等待测试音验证"
    private(set) var permissionStatus = "等待权限检查"
    private(set) var checkingSpeech = false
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
            presses = 0
            releases = 0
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
            presses = 0
            releases = 0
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
        "Space 按下 \(presses) / 释放 \(releases) · K 按下 \(textPresses) · " + duplicateStatus
    }

    private func handle(_ shortcut: HotkeyManager.Shortcut, _ edge: HotkeyManager.Edge) {
        switch (shortcut, edge) {
        case (.pushToTalk, .pressed): presses += 1
        case (.pushToTalk, .released): releases += 1
        case (.textInput, .pressed):
            textPresses += 1
            showInput()
        case (.textInput, .released): break
        }
        hotkeyStatus = hotkeyCounts
    }

    func checkSpeech() async {
        guard !checkingSpeech else { return }
        checkingSpeech = true
        speechStatus = ["正在检查中文离线识别…"]
        defer { checkingSpeech = false }
        let result = await OfflineSpeechProbe.run()
        speechStatus = ["原生：\(result.native)", "旧版：\(result.legacy)", "麦克风：\(result.microphone)"]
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
        let accessibility = AXIsProcessTrusted() ? "已授权" : "未授权"
        let microphone = OfflineSpeechProbe.microphonePermission(AVCaptureDevice.authorizationStatus(for: .audio))
        let speech = OfflineSpeechProbe.speechPermission(SFSpeechRecognizer.authorizationStatus())
        permissionStatus = "辅助功能 \(accessibility) · 麦克风 \(microphone) · 旧版语音 \(speech)"
    }

    func requestMicrophone() async {
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        refreshPermissions()
    }

    func requestLegacySpeech() async {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { _ in continuation.resume() }
        }
        refreshPermissions()
    }
}
