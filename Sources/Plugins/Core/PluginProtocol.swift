import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import SwiftUI

enum PluginPermission: String, Codable, Hashable, Sendable, CaseIterable {
    case screenRecording = "screen_recording"
    case accessibility = "accessibility"

    var title: String {
        switch self {
        case .screenRecording: return "屏幕录制"
        case .accessibility: return "辅助功能"
        }
    }

    var usageDescription: String {
        switch self {
        case .screenRecording: return "用于截取你框选的屏幕区域并进行本地文字识别（不上传截图）"
        case .accessibility: return "用于读取前台窗口上下文"
        }
    }

    @MainActor
    var isGranted: Bool {
        switch self {
        case .screenRecording:
            return CGPreflightScreenCaptureAccess()
        case .accessibility:
            return AXIsProcessTrusted()
        }
    }

    @MainActor
    func requestAccess() {
        switch self {
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
            openSystemSettings()
        case .accessibility:
            AccessibilityStatus.shared.requestAndOpenSettings()
        }
    }

    @MainActor
    func openSystemSettings() {
        let urlString: String
        switch self {
        case .screenRecording:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .accessibility:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        }
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }
}

struct PluginHotkey: Codable, Equatable, Hashable, Sendable {
    let keyCode: UInt32
    let carbonModifiers: UInt32

    static let optionS = PluginHotkey(
        keyCode: UInt32(kVK_ANSI_S),
        carbonModifiers: UInt32(optionKey)
    )

    init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: UInt32 = 0
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        // 至少需要一个修饰键，避免把普通字母键注册成全局热键。
        guard modifiers != 0 else { return nil }
        let code = UInt32(event.keyCode)
        // 忽略纯修饰键本身
        let modifierOnlyCodes: Set<UInt32> = [
            UInt32(kVK_Command), UInt32(kVK_RightCommand),
            UInt32(kVK_Shift), UInt32(kVK_RightShift),
            UInt32(kVK_Option), UInt32(kVK_RightOption),
            UInt32(kVK_Control), UInt32(kVK_RightControl),
            UInt32(kVK_CapsLock), UInt32(kVK_Function),
            UInt32(kVK_Escape),
        ]
        guard !modifierOnlyCodes.contains(code) else { return nil }
        self.keyCode = code
        self.carbonModifiers = modifiers
    }

    var displayString: String {
        var parts: [String] = []
        if carbonModifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
        if carbonModifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
        if carbonModifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
        if carbonModifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }
        parts.append(Self.keyName(for: keyCode))
        return parts.joined()
    }

    static func keyName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default: return "Key(\(keyCode))"
        }
    }
}

struct PluginManifest: Equatable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let version: String
    let summary: String
    let actionTitle: String
    let iconName: String
    let defaultEnabled: Bool
    let requiredPermissions: [PluginPermission]
    let defaultHotkey: PluginHotkey?
}

@MainActor
protocol PixelPetPlugin: AnyObject {
    var manifest: PluginManifest { get }
    var isRunning: Bool { get }
    func activate(context: PluginHostContext)
    func deactivate()
    func trigger()
    /// 隐身、锁屏或系统暂停时取消进行中的任务并收起本插件浮窗/遮罩，保持插件仍为启用。
    func interrupt()
    func makeSettingsView(context: PluginHostContext) -> AnyView?
}

extension PixelPetPlugin {
    func interrupt() {}
    func makeSettingsView(context: PluginHostContext) -> AnyView? { nil }
}
