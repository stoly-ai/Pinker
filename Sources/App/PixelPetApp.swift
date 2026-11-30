import AppKit
import SwiftUI

enum MenuBarIcon {
    static let relativePath = "Skins/DefaultBocchi/menubar-bocchi.png"
    static let pointSize = NSSize(width: 22, height: 22)

    static func makeImage(in bundle: Bundle = .main) -> NSImage {
        let url = bundle.resourceURL?.appendingPathComponent(relativePath)
        let image = NSImage(size: pointSize)
        image.isTemplate = false
        if let url,
           let source = NSImage(contentsOf: url),
           let tiff = source.tiffRepresentation,
           let bitmap = NSBitmapImageRep(data: tiff),
           let cgImage = bitmap.cgImage {
            let representation = NSBitmapImageRep(cgImage: cgImage)
            representation.size = pointSize
            image.addRepresentation(representation)
        }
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
                .accessibilityLabel("PixelPet")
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
