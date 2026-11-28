import AppKit
import SwiftUI

@main
struct PixelPetApp: App {
    @NSApplicationDelegateAdaptor(PixelPetAppDelegate.self) private var appDelegate
    @State private var m0Probe = M0DesktopVoiceController()

    var body: some Scene {
        MenuBarExtra("PixelPet", systemImage: "pawprint") {
            Menu("M0 实机验证") { M0DesktopVoiceMenu(probe: m0Probe) }
            Divider()
            Button("Quit PixelPet") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }
}

private final class PixelPetAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    #if DEBUG
    private var activationNotifications = 0

    func applicationDidBecomeActive(_ notification: Notification) {
        activationNotifications += 1
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        switch CommandLine.arguments.dropFirst().first {
        case "--m0-speech":
            Task {
                let result = await OfflineSpeechProbe.run()
                print("SpeechAnalyzer: \(result.native)")
                print("SFSpeechRecognizer: \(result.legacy)")
                print("麦克风: \(result.microphone)")
                NSApplication.shared.terminate(nil)
            }
        case "--m0-window":
            Task { await checkPanels() }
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
        default: break
        }
    }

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
