import AppKit
import SwiftUI

@main
struct PixelPetApp: App {
    @NSApplicationDelegateAdaptor(PixelPetAppDelegate.self) private var appDelegate
    @ObservedObject private var accessibility = AccessibilityStatus.shared
    var body: some Scene {
        let desktop = appDelegate.desktop
        MenuBarExtra("PixelPet", systemImage: "pawprint") {
            Toggle("彻底隐身 / 专注模式", isOn: Binding(
                get: { desktop.focusHidden }, set: desktop.setFocusHidden
            ))
            Toggle("双击桌面召唤", isOn: Binding(
                get: { desktop.desktopSummonEnabled }, set: desktop.setDesktopSummonEnabled
            ))
            Toggle("无痕对话模式", isOn: Binding(get: { desktop.incognito }, set: desktop.setIncognito))
            Text("无痕对话不写入本地记忆库。使用云端模型时，消息仍会发送给模型提供商。")
            Button("和桌宠聊天 (⌃⌥K)") { appDelegate.experience.openTextInput() }
            Button("记忆本与设置…") { appDelegate.experience.openManagement() }
            Button("在 Finder 中打开记忆目录") { appDelegate.experience.revealMemory() }
            if !accessibility.isTrusted {
                Button("开启辅助功能权限…") { accessibility.requestAndOpenSettings() }
            } else {
                Button("辅助功能权限已开启") {}
                    .disabled(true)
            }
            Divider()
            Menu("切换 / 导入宠物包") {
                Text("当前角色  \(desktop.petName)")
                Button("导入宠物包文件夹…") { desktop.choosePack() }
                Button("恢复默认角色（后藤一里）") { desktop.useBuiltIn() }
                    .disabled(desktop.isUsingBuiltIn)
                if let message = desktop.packMessage { Text(message) }
            }
            Button("恢复位置") { desktop.restorePosition() }
            Toggle("开机自启", isOn: Binding(get: { desktop.loginEnabled }, set: desktop.setLoginEnabled))
            if let message = desktop.loginMessage { Text(message) }
            Divider()
            Menu("M0 实机验证") { M0DesktopVoiceMenu(probe: appDelegate.m0Probe) }
                .onAppear {
                    accessibility.refresh()
                    desktop.refreshLogin()
                }
            Divider()
            Button("Quit PixelPet") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }
}

@MainActor
private final class PixelPetAppDelegate: NSObject, NSApplicationDelegate {
    let desktop: PetDesktopController
    let hotkeys: HotkeyHub
    let m0Probe: M0DesktopVoiceController
    let experience: ChatExperience

    override init() {
        let desktop = PetDesktopController()
        let hotkeys = HotkeyHub()
        self.desktop = desktop
        self.hotkeys = hotkeys
        m0Probe = M0DesktopVoiceController(sharedHotkeys: hotkeys)
        experience = ChatExperience(desktop: desktop, hotkeys: hotkeys)
        super.init()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        desktop.onPause = { [weak self] in self?.m0Probe.setSuspended($0) }
        desktop.prepareLifecycle()
    }

    #if DEBUG
    private var activationNotifications = 0

    func applicationDidBecomeActive(_ notification: Notification) {
        activationNotifications += 1
    }
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        switch CommandLine.arguments.dropFirst().first {
        case "--m0-window":
            Task { await checkPanels() }
            return
        case "--m0-audio":
            if #available(macOS 14.2, *) {
                Task {
                    do {
                        let result = try await AudioProcessProbe.checkPlayback()
                        for (phase, snapshot) in [("before", result.before), ("during", result.during), ("after", result.after)] {
                            print("\(phase): objects=\(snapshot.processCount) output=\(snapshot.activeOutputCount) io=\(snapshot.activeIOCount) bundleIDPresent=\(snapshot.bundleIDCount) unreadable=\(snapshot.unreadableCount) ownOutput=\(snapshot.ownOutputActive)")
                        }
                        NSApplication.shared.terminate(nil)
                    } catch {
                        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                        exit(EXIT_FAILURE)
                    }
                }
            } else {
                FileHandle.standardError.write(Data("音频进程查询需要 macOS 14.2+\n".utf8))
                exit(EXIT_FAILURE)
            }
            return
        default: break
        }
        #endif
        desktop.start()
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            experience.start()
        }
    }

    #if DEBUG
    @MainActor
    private func checkPanels() async {
        let app = NSApplication.shared
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let initialActivationNotifications = activationNotifications
        let overlay = PetOverlayPanel()
        let hud = BubbleHUDPanel { _ in }
        overlay.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(150))
        print("policy=\(app.activationPolicy()) overlayVisible=\(overlay.isVisible) overlayKey=\(overlay.isKeyWindow) appActive=\(app.isActive)")

        hud.present(above: overlay)
        try? await Task.sleep(for: .milliseconds(150))
        let foregroundUnchanged = foreground.map { $0 == NSWorkspace.shared.frontmostApplication?.processIdentifier }
        print("hudKey=\(hud.isKeyWindow) inputFocused=\(hud.firstResponder is NSTextView) appKitActive=\(app.isActive) frontmost=\(NSRunningApplication.current.isActive) foregroundUnchanged=\(foregroundUnchanged.map(String.init) ?? "unknown")")
        hud.dismiss()
        try? await Task.sleep(for: .milliseconds(150))
        print("dismissedKey=\(hud.isKeyWindow) appKitActive=\(app.isActive) activationNotifications=\(activationNotifications - initialActivationNotifications)")
        overlay.orderOut(nil)
        app.terminate(nil)
    }
    #endif
}
