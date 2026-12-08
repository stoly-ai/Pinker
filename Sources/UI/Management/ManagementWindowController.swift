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
    private static let defaultContentSize = NSSize(width: 660, height: 620)
    private static let minimumContentSize = NSSize(width: 560, height: 460)
    private static let maximumContentWidth: CGFloat = 760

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
            contentRect: NSRect(origin: .zero, size: Self.defaultContentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "记忆本与设置"
        window.isReleasedWhenClosed = false
        window.delegate = self
        releasedContent = false
        window.contentView = makeContent()
        // 设置面板保持紧凑：记住用户收窄后的尺寸，但不再允许拉成整屏宽。
        window.contentMinSize = Self.minimumContentSize
        window.contentMaxSize = NSSize(width: Self.maximumContentWidth, height: 1400)
        let current = window.contentLayoutRect.size
        let targetWidth = min(max(current.width, Self.minimumContentSize.width), Self.maximumContentWidth)
        let targetHeight = max(current.height, Self.minimumContentSize.height)
        window.setContentSize(NSSize(width: targetWidth, height: targetHeight))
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

enum ManagementSection: String, CaseIterable, Identifiable {
    case memory = "记忆本"
    case tools = "情境与工具"
    case plugins = "插件"
    case model = "模型与外观"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .memory: return "book.closed"
        case .tools: return "slider.horizontal.3"
        case .plugins: return "puzzlepiece.extension"
        case .model: return "cpu"
        }
    }

    var detail: String {
        switch self {
        case .memory: return "关于我、待办与复习卡"
        case .tools: return "宠物、开机与睡眠整理"
        case .plugins: return "插件开关、快捷键与权限"
        case .model: return "云端模型与权限诊断"
        }
    }
}

struct ManagementRootView: View {
    @Bindable var memory: MemoryBookModel
    @Bindable var settings: SettingsModel
    @Bindable var plugins: PluginManager
    @State private var section: ManagementSection = .memory

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            Group {
                switch section {
                case .memory:
                    MemoryBookView(model: memory)
                case .tools:
                    SettingsToolsView(model: settings)
                case .plugins:
                    PluginsSettingsView(manager: plugins)
                case .model:
                    SettingsModelView(model: settings)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 560, minHeight: 460)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(ManagementSection.allCases) { item in
                Button {
                    section = item
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.icon)
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 18)
                        Text(item.rawValue)
                            .font(.system(size: 13, weight: section == item ? .semibold : .regular))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(section == item ? Color.accentColor.opacity(0.16) : .clear)
                    )
                    .foregroundStyle(section == item ? Color.accentColor : Color.primary)
                }
                .buttonStyle(.plain)
                .help(item.detail)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.top, 16)
        .frame(width: 152)
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}
