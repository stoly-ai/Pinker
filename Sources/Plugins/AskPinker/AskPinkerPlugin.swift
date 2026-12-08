import AppKit
import Foundation

/// 官方插件：划词问 Pinker（鼠标划选文字弹出半透明「问问 Pinker」浮条，附「翻译 / 解释 / 扩展」3 个横向快捷按钮）。
@MainActor
final class AskPinkerPlugin: PixelPetPlugin {
    static let pluginID = "com.pixelpet.plugin.ask-pinker"

    let manifest = PluginManifest(
        id: AskPinkerPlugin.pluginID,
        name: "划词问 Pinker",
        version: "1.0.0",
        summary: "用鼠标划选任意不熟悉的词或段落，下方自动弹出毛玻璃「问问 Pinker」浮条，附带「翻译 / 解释 / 扩展」快捷按钮",
        actionTitle: "划词问 Pinker",
        iconName: "sparkles",
        defaultEnabled: true,
        requiredPermissions: [.accessibility],
        defaultHotkey: nil
    )

    private(set) var isRunning = false

    private weak var context: PluginHostContext?
    private let monitor: any TextSelectionMonitoring
    private let pill: AskPinkerPillPanel
    private let permissionCheck: @MainActor () -> Bool
    private var answerTask: Task<Void, Never>?

    init(
        monitor: any TextSelectionMonitoring = AccessibilitySelectionMonitor(),
        pill: AskPinkerPillPanel = AskPinkerPillPanel(),
        permissionCheck: @escaping @MainActor () -> Bool = { PluginPermission.accessibility.isGranted }
    ) {
        self.monitor = monitor
        self.pill = pill
        self.permissionCheck = permissionCheck
        wireCallbacks()
    }

    func activate(context: PluginHostContext) {
        self.context = context
        monitor.start()
    }

    func deactivate() {
        interrupt()
        monitor.stop()
        context = nil
    }

    func interrupt() {
        cancelActiveTasks()
        pill.dismiss()
    }

    /// 手动触发（例如从菜单栏点击）：优先读取当前划选文字，否则读取剪贴板文字。
    func trigger() {
        guard let context else { return }
        guard !context.isStealthHidden, !context.isSystemPaused else { return }

        if let selected = monitor.readCurrentSelection() {
            openAskBubble(for: selected)
            return
        }
        if let clip = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           clip.count >= 2 {
            openAskBubble(for: String(clip.prefix(4000)))
            return
        }

        if !permissionCheck() {
            context.presentBubble(
                title: "划词问 Pinker",
                text: "需要先开启「辅助功能」权限才能自动感应鼠标划选的文字。你可以到「记忆本与设置 → 插件」一键开启。",
                sourceText: nil,
                copyText: nil,
                onCancel: nil
            )
            return
        }

        context.presentBubble(
            title: "划词问 Pinker",
            text: "先用鼠标划选任意一段文字（或复制一段文字），就能弹出「问问 Pinker」啦。",
            sourceText: nil,
            copyText: nil,
            onCancel: nil
        )
    }

    func openAskBubble(for selectedText: String) {
        guard let context else { return }
        guard !context.isStealthHidden, !context.isSystemPaused else { return }
        pill.dismiss()
        cancelActiveTasks()

        if !context.hasUsableModel {
            context.requestModelOnboarding()
            return
        }

        let prompts = QuickPromptGenerator.defaultPrompts(for: selectedText)
        context.presentSelectionPrompt(
            title: "问问 Pinker",
            selectedText: selectedText,
            prompts: prompts,
            onSelectPrompt: { [weak self] prompt in
                self?.askQuestion(selectedText: selectedText, question: prompt.instruction, displayTitle: prompt.title)
            },
            onSubmitCustom: { [weak self] question in
                self?.askQuestion(selectedText: selectedText, question: question, displayTitle: "Pinker")
            },
            onCancel: { [weak self] in
                self?.cancelActiveTasks()
            }
        )
    }

    private func askQuestion(selectedText: String, question: String, displayTitle: String) {
        guard let context else { return }
        answerTask?.cancel()

        isRunning = true
        context.setPetBusy(true)
        context.presentBubble(
            title: displayTitle,
            text: "Pinker 正在思考…",
            sourceText: selectedText,
            copyText: nil,
            onCancel: { [weak self] in
                self?.cancelActiveTasks()
            }
        )

        answerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isRunning = false
                self.answerTask = nil
            }
            let request = QuickPromptGenerator.makeAnswerRequest(selectedText: selectedText, userQuestion: question)
            var accumulated = ""
            do {
                for try await chunk in context.streamLLM(request) {
                    if Task.isCancelled { break }
                    if case .text(let fragment) = chunk, !fragment.isEmpty {
                        accumulated += fragment
                        let display = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
                        context.updateBubble(
                            text: display.isEmpty ? "Pinker 正在思考…" : display,
                            sourceText: selectedText,
                            copyText: display.isEmpty ? nil : display
                        )
                    }
                }
                let final = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
                if final.isEmpty, !Task.isCancelled {
                    context.updateBubble(
                        text: "暂时没有生成回答，请稍后再试。",
                        sourceText: selectedText,
                        copyText: nil
                    )
                }
                context.setPetBusy(false)
            } catch is CancellationError {
                context.setPetBusy(false)
            } catch {
                context.setPetBusy(false)
                context.updateBubble(
                    text: "回答失败：\(error.localizedDescription)",
                    sourceText: selectedText,
                    copyText: nil
                )
                context.triggerPetFailure()
            }
        }
    }

    private func cancelActiveTasks() {
        answerTask?.cancel()
        answerTask = nil
        if isRunning {
            isRunning = false
            context?.setPetBusy(false)
        }
    }

    private func wireCallbacks() {
        monitor.onSelectionDetected = { [weak self] text, point in
            guard let self, let context = self.context else { return }
            guard !context.isStealthHidden, !context.isSystemPaused else { return }
            self.pill.present(text: text, near: point)
        }
        monitor.onSelectionCleared = { [weak self] in
            self?.pill.dismiss()
        }
        pill.onAsk = { [weak self] text in
            self?.openAskBubble(for: text)
        }
    }
}
