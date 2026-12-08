import Carbon.HIToolbox
import Foundation

/// 官方插件：Pinker 暂存架（把文件拖到 Pinker 身上暂存，按 ⌥D 或点菜单随时拖出到其他应用）。
@MainActor
final class DropShelfPlugin: PixelPetPlugin {
    static let pluginID = "com.pixelpet.plugin.drop-shelf"

    let manifest = PluginManifest(
        id: DropShelfPlugin.pluginID,
        name: "Pinker 暂存架",
        version: "1.0.0",
        summary: "把文件直接拖到 Pinker 身上暂存，按 ⌥D 打开毛玻璃小抽屉随时拖进微信、邮件或其他文件夹（零权限、不占硬盘）",
        actionTitle: "打开暂存架",
        iconName: "tray.and.arrow.down",
        defaultEnabled: true,
        requiredPermissions: [],
        defaultHotkey: PluginHotkey(keyCode: UInt32(kVK_ANSI_D), carbonModifiers: UInt32(optionKey))
    )

    let store: DropShelfStore
    private let panel: DropShelfPanel
    private weak var context: PluginHostContext?

    var isRunning: Bool { panel.isVisible }

    init(store: DropShelfStore = DropShelfStore(), panel: DropShelfPanel = DropShelfPanel()) {
        self.store = store
        self.panel = panel
        wirePanel()
    }

    func activate(context: PluginHostContext) {
        self.context = context
        context.setPetFileDropHandler { [weak self] urls in
            self?.handleDroppedFiles(urls)
        }
    }

    func deactivate() {
        interrupt()
        context?.setPetFileDropHandler(nil)
        context = nil
    }

    func interrupt() {
        panel.orderOut(nil)
    }

    func trigger() {
        guard let context, !context.isStealthHidden, !context.isSystemPaused else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            store.refreshExistence()
            panel.present(items: store.items, near: context.petOverlayPanel())
        }
    }

    func handleDroppedFiles(_ urls: [URL]) {
        guard let context, !context.isStealthHidden, !context.isSystemPaused else { return }
        store.refreshExistence()
        _ = store.add(urls: urls)
        panel.present(items: store.items, near: context.petOverlayPanel())
    }

    private func wirePanel() {
        panel.onDropMoreFiles = { [weak self] urls in
            self?.handleDroppedFiles(urls)
        }
        panel.onRemoveItem = { [weak self] id in
            guard let self else { return }
            self.store.remove(id: id)
            self.panel.reload(items: self.store.items, near: self.context?.petOverlayPanel())
        }
        panel.onClearAll = { [weak self] in
            guard let self else { return }
            self.store.clear()
            self.panel.reload(items: self.store.items, near: self.context?.petOverlayPanel())
        }
    }
}
