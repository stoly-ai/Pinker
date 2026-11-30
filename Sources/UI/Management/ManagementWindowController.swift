import AppKit
import SwiftUI

@MainActor
protocol AppActivationSwitching: AnyObject {
    var policy: NSApplication.ActivationPolicy { get }
    func setPolicy(_ policy: NSApplication.ActivationPolicy)
    func activate()
}

@MainActor
final class NSAppActivation: AppActivationSwitching {
    var policy: NSApplication.ActivationPolicy { NSApp.activationPolicy() }
    func setPolicy(_ policy: NSApplication.ActivationPolicy) { NSApp.setActivationPolicy(policy) }
    func activate() { NSApp.activate(ignoringOtherApps: true) }
}

@MainActor
final class ManagementWindowController: NSObject, NSWindowDelegate {
    private let activation: any AppActivationSwitching
    private let makeContent: () -> NSView
    private var window: NSWindow?
    private var previousPolicy: NSApplication.ActivationPolicy?
    private(set) var releasedContent = false

    init(activation: any AppActivationSwitching, makeContent: @escaping () -> NSView) {
        self.activation = activation
        self.makeContent = makeContent
    }

    func open() {
        if previousPolicy == nil {
            previousPolicy = activation.policy
            if activation.policy != .regular {
                activation.setPolicy(.regular)
            }
        }
        let window = self.window ?? NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "记忆本与设置"
        window.isReleasedWhenClosed = false
        window.delegate = self
        releasedContent = false
        window.contentView = makeContent()
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        activation.activate()
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        releasedContent = true
        if let previousPolicy {
            activation.setPolicy(previousPolicy)
        }
        self.previousPolicy = nil
    }
}

struct ManagementRootView: View {
    @Bindable var memory: MemoryBookModel
    @Bindable var settings: SettingsModel

    var body: some View {
        TabView {
            MemoryBookView(model: memory)
                .tabItem { Label("记忆本", systemImage: "book") }
            SettingsToolsView(model: settings)
                .tabItem { Label("情境与工具", systemImage: "slider.horizontal.3") }
            SettingsModelView(model: settings)
                .tabItem { Label("模型与外观", systemImage: "cpu") }
        }
        .frame(minWidth: 720, minHeight: 540)
    }
}
