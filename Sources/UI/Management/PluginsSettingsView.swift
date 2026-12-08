import AppKit
import SwiftUI

struct PluginsSettingsView: View {
    @Bindable var manager: PluginManager
    @ObservedObject private var accessibility = AccessibilityStatus.shared
    @State private var recordingPluginID: String?
    @State private var screenCaptureGranted = PluginPermission.screenRecording.isGranted

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsPageHeader(
                title: "插件",
                subtitle: "扩展桌宠的桌面能力，内置插件输出默认不写入记忆本"
            )
            Form {
                ForEach(manager.plugins, id: \.manifest.id) { plugin in
                    pluginSection(for: plugin)
                }
            }
            .formStyle(.grouped)
        }
        .onAppear {
            refreshPermissions()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissions()
        }
    }

    private func refreshPermissions() {
        screenCaptureGranted = PluginPermission.screenRecording.isGranted
        accessibility.refresh()
    }

    @ViewBuilder
    private func pluginSection(for plugin: any PixelPetPlugin) -> some View {
        let manifest = plugin.manifest
        let enabled = manager.isEnabled(manifest.id)
        let hotkey = manager.hotkey(for: manifest.id)
        let status = manager.hotkeyStatus[manifest.id]

        Section {
            Toggle(isOn: Binding(
                get: { manager.isEnabled(manifest.id) },
                set: { manager.setEnabled($0, for: manifest.id) }
            )) {
                HStack(spacing: 8) {
                    Image(systemName: manifest.iconName)
                        .foregroundStyle(enabled ? Color.accentColor : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(manifest.name)
                            .font(.headline)
                        Text(manifest.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if manifest.defaultHotkey != nil {
                LabeledContent("触发快捷键") {
                    HStack(spacing: 8) {
                        HotkeyRecorderButton(
                            hotkey: hotkey,
                            isRecording: recordingPluginID == manifest.id,
                            onStartRecording: { recordingPluginID = manifest.id },
                            onCaptured: { captured in
                                recordingPluginID = nil
                                _ = manager.setHotkey(captured, for: manifest.id)
                            },
                            onCancel: {
                                if recordingPluginID == manifest.id {
                                    recordingPluginID = nil
                                }
                            }
                        )
                        if let defaultKey = manifest.defaultHotkey, hotkey != defaultKey {
                            Button("恢复默认") {
                                recordingPluginID = nil
                                manager.resetHotkey(for: manifest.id)
                            }
                            .controlSize(.small)
                        }
                    }
                }
                .disabled(!enabled)
            }

            if let status, !status.isEmpty {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            ForEach(manifest.requiredPermissions, id: \.self) { permission in
                let granted = permission == .screenRecording ? screenCaptureGranted : accessibility.isTrusted
                LabeledContent("\(permission.title)权限") {
                    HStack(spacing: 8) {
                        Text(granted ? "已授权" : "未授权")
                            .font(.callout)
                            .foregroundStyle(granted ? .green : .secondary)
                        if !granted {
                            Button("前往开启…") {
                                permission.requestAccess()
                            }
                            .controlSize(.small)
                        }
                        Button("刷新") {
                            refreshPermissions()
                        }
                        .controlSize(.small)
                    }
                }
            }

            if let context = manager.context(for: manifest.id),
               let customView = plugin.makeSettingsView(context: context) {
                customView
                    .disabled(!enabled)
            }

            HStack {
                Button("立即体验「\(manifest.actionTitle)」") {
                    manager.trigger(pluginID: manifest.id)
                }
                .disabled(!enabled)
                Spacer()
                Text("v\(manifest.version)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

private struct HotkeyRecorderButton: View {
    let hotkey: PluginHotkey?
    let isRecording: Bool
    let onStartRecording: () -> Void
    let onCaptured: (PluginHotkey) -> Void
    let onCancel: () -> Void

    @State private var monitor: Any?

    var body: some View {
        Button {
            if isRecording {
                stopMonitoring()
                onCancel()
            } else {
                onStartRecording()
                startMonitoring()
            }
        } label: {
            Text(isRecording ? "请按下组合键…" : (hotkey?.displayString ?? "未设置"))
                .font(.system(.callout, design: .rounded).weight(.medium))
                .frame(minWidth: 74)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .onChange(of: isRecording) { _, active in
            if !active {
                stopMonitoring()
            }
        }
        .onDisappear {
            stopMonitoring()
        }
    }

    private func startMonitoring() {
        stopMonitoring()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            if event.keyCode == 53 { // Escape
                stopMonitoring()
                onCancel()
                return nil
            }
            if let captured = PluginHotkey(event: event) {
                stopMonitoring()
                onCaptured(captured)
                return nil
            }
            return nil
        }
    }

    private func stopMonitoring() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
