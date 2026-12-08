import AppKit
import SwiftUI

enum MenuBarIcon {
    static let relativePath = "Skins/DefaultBocchi/menubar-bocchi.png"
    static let pointSize = NSSize(width: 22, height: 22)
    static let fallbackSymbolName = "person.crop.circle.fill"

    static func makeImage(in bundle: Bundle = .main, relativePath: String = relativePath) -> NSImage {
        makeImage(from: bundle.resourceURL?.appendingPathComponent(relativePath))
    }

    static func makeImage(from url: URL?) -> NSImage {
        if let url,
           let source = NSImage(contentsOf: url),
           source.isValid,
           let tiff = source.tiffRepresentation,
           let bitmap = NSBitmapImageRep(data: tiff),
           let cgImage = bitmap.cgImage,
           cgImage.width > 0,
           cgImage.height > 0 {
            let image = NSImage(size: pointSize)
            image.isTemplate = false
            let representation = NSBitmapImageRep(cgImage: cgImage)
            representation.size = pointSize
            image.addRepresentation(representation)
            return image
        }
        return fallbackImage()
    }

    static func fallbackImage() -> NSImage {
        let symbol = NSImage(systemSymbolName: fallbackSymbolName, accessibilityDescription: "PixelPet")
        let configured = symbol?.withSymbolConfiguration(.init(pointSize: pointSize.width, weight: .medium))
        let image = configured ?? symbol ?? NSImage(size: pointSize)
        image.size = pointSize
        image.isTemplate = true
        return image
    }
}

@main
struct PixelPetApp: App {
    @NSApplicationDelegateAdaptor(PixelPetAppDelegate.self) private var appDelegate
    var body: some Scene {
        let desktop = appDelegate.desktop
        MenuBarExtra {
            Toggle("彻底隐身", isOn: Binding(
                get: { desktop.focusHidden }, set: desktop.setFocusHidden
            ))
            Toggle("无痕对话", isOn: Binding(get: { desktop.incognito }, set: desktop.setIncognito))
            Button("记忆本与设置") { appDelegate.experience.openManagement() }
            if !appDelegate.experience.pluginManager.enabledPlugins.isEmpty {
                Divider()
                ForEach(appDelegate.experience.pluginManager.enabledPlugins, id: \.manifest.id) { plugin in
                    let shortcut = appDelegate.experience.pluginManager.hotkey(for: plugin.manifest.id)?.displayString
                    let title = shortcut.map { "\(plugin.manifest.actionTitle)（\($0)）" } ?? plugin.manifest.actionTitle
                    Button(title) {
                        appDelegate.experience.pluginManager.trigger(pluginID: plugin.manifest.id)
                    }
                    .disabled(desktop.focusHidden)
                }
            }
            Divider()
            Menu("切换宠物包") {
                Text("当前 \(desktop.petName)")
                Button("导入宠物包…") { desktop.choosePack() }
                Button("恢复默认角色") { desktop.useBuiltIn() }
                    .disabled(desktop.isUsingBuiltIn)
                if let message = desktop.packMessage { Text(message) }
            }
            Button("恢复位置") { desktop.restorePosition() }
            Menu("试动作") {
                ForEach(desktop.previewablePoses) { item in
                    Button(desktop.previewingPoseId == item.id ? "✓ \(item.title)" : item.title) {
                        desktop.previewPose(item.id)
                    }
                }
                Divider()
                Button("停止试动作") { desktop.stopPosePreview() }
                    .disabled(desktop.previewingPoseId == nil)
            }
            Toggle("开机自启", isOn: Binding(get: { desktop.loginEnabled }, set: desktop.setLoginEnabled))
                .onAppear { desktop.refreshLogin() }
            if let message = desktop.loginMessage { Text(message) }
            Divider()
            Button("退出") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        } label: {
            Image(nsImage: MenuBarIcon.makeImage())
                .renderingMode(.original)
                .accessibilityLabel("Pinker")
        }
    }
}

@MainActor
private final class PixelPetAppDelegate: NSObject, NSApplicationDelegate {
    let desktop: PetDesktopController
    let experience: ChatExperience

    override init() {
        let desktop = PetDesktopController()
        self.desktop = desktop
        experience = ChatExperience(desktop: desktop)
        super.init()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        desktop.prepareLifecycle()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            desktop.start()
            experience.start()
        }
    }
}
