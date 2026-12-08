import AppKit
import ApplicationServices
import SwiftUI

/// 彻底隐身时收起气泡，不打断正在打的字以外的文字聊天入口。
@MainActor
final class ChatSurface {
    private(set) var focusHidden = false
    private(set) var bubbleText: String?
    var onEnterStealth: () -> Void = {}

    func setFocusHidden(_ hidden: Bool) {
        let entered = hidden && !focusHidden
        focusHidden = hidden
        if entered {
            bubbleText = nil
            onEnterStealth()
        }
    }

    @discardableResult
    func showReply(_ text: String) -> Bool {
        guard !focusHidden else { return false }
        bubbleText = text
        return true
    }
}

@MainActor
final class ChatExperience {
    let desktop: PetDesktopController
    let pluginManager: PluginManager
    private let surface = ChatSurface()
    private var container: AppContainer?
    private var chat: ChatTurnController?
    private var companion: CompanionScheduler?
    private var openingLine = ""
    private var pluginFollowUpContext = ""
    private var pluginFollowUpSource: String?
    private var pluginFollowUpTask: Task<Void, Never>?
    private var systemPaused = false
    private var idleSleepTask: Task<Void, Never>?
    private var activeIdleSleepTask: Task<SleepConsolidationResult, Error>?
    private var idleConsolidating = false
    private var cachedDueTodo: (id: String, title: String)?
    private var cachedDueReview: (id: String, topic: String)?
    var autoConsolidateForTests: (@Sendable () async throws -> SleepConsolidationResult)?
    var streamStatelessForTests: ((LLMRequest) -> AsyncThrowingStream<LLMOutputChunk, Error>)?
    private var management: ManagementWindowController?
    private var memoryBook: MemoryBookModel?
    private var settingsModel: SettingsModel?
    private var onboarding: NSWindow?
    private var hud: BubbleHUDPanel?
    private var startupNote = ""

    init(desktop: PetDesktopController, pluginManager: PluginManager = PluginManager()) {
        self.desktop = desktop
        self.pluginManager = pluginManager
        pluginManager.register(ScreenTranslatePlugin())
        pluginManager.register(AskPinkerPlugin())
        pluginManager.register(DropShelfPlugin())
    }

    func start() {
        guard chat == nil else { return }
        if container == nil {
            do {
                container = try AppContainer.live()
            } catch {
                startupNote = "记忆目录还不能用"
            }
        }
        let turn = ChatTurnController { [weak self] text, incognito in
            guard let self, let container = self.container else {
                return AsyncThrowingStream { $0.finish(throwing: ChatExperienceError.memoryUnavailable) }
            }
            return container.reply(to: text, incognito: incognito) { notice in
                Task { @MainActor [weak self] in
                    let canUndo = (notice.kind == .todo || notice.kind == .reviewCard || notice.kind == .aboutMe)
                    let undo: (() -> Void)? = canUndo ? {
                        Task { @MainActor [weak self] in
                            await self?.container?.deleteCapturedMemory(notice)
                            await self?.memoryBook?.loadAll()
                        }
                    } : nil
                    self?.showCaptureNotice("已顺手记下：\(notice.summary)", onUndo: undo)
                }
            }
        }
        turn.incognito = { [weak self] in self?.desktop.incognito ?? false }
        turn.needsOnboarding = { [weak self] in self?.container?.settings.hasUsableModel != true }
        turn.onNeedsOnboarding = { [weak self] in self?.showOnboarding() }
        turn.send = { [weak self] event in self?.desktop.send(event) }
        turn.onVisibleText = { [weak self] text in self?.showReply(text) }
        turn.onFailure = { [weak self] in self?.desktop.noteFailure() }
        chat = turn
        hud = BubbleHUDPanel { [weak self] text in self?.submitFromHUD(text) }
        hud?.onPluginFollowUp = { [weak self] text in self?.submitPluginFollowUp(text) }
        hud?.onCancel = { [weak turn] in turn?.cancel() }
        hud?.onDismiss = { [weak self] in self?.desktop.setChatting(false) }
        desktop.onDoubleClick = { [weak self] in self?.openTextInput() }
        desktop.onFocusHidden = { [weak self] hidden in
            self?.surface.setFocusHidden(hidden)
        }
        desktop.onPause = { [weak self] paused in
            self?.setSystemPaused(paused)
        }
        surface.onEnterStealth = { [weak self] in self?.silenceForStealth() }
        let companion = CompanionScheduler(
            desktop: desktop,
            defaults: container?.defaults ?? .standard
        ) { [weak self] in
            if let pace = self?.settingsModel?.companionPace { return pace }
            let raw = self?.container?.defaults.string(forKey: ModelPreferenceKey.companionPace) ?? ""
            return CompanionPace(rawValue: raw) ?? .quiet
        }
        companion.onOpenChat = { [weak self] line in self?.openTextInput(preface: line) }
        companion.nextDueTodo = { [weak self] now in
            guard let self else { return nil }
            Task { @MainActor [weak self] in await self?.refreshDueReminders(at: now) }
            return self.cachedDueTodo
        }
        companion.onTodoReminded = { [weak self] id, now in
            self?.cachedDueTodo = nil
            Task { @MainActor [weak self] in
                try? await self?.container?.memory.markReminded(id: id, at: now)
            }
        }
        companion.nextDueReviewCard = { [weak self] now in
            guard let self else { return nil }
            Task { @MainActor [weak self] in await self?.refreshDueReminders(at: now) }
            return self.cachedDueReview
        }
        companion.onReviewPrompted = { [weak self] id, now in
            self?.cachedDueReview = nil
            Task { @MainActor [weak self] in
                try? await self?.container?.memory.recordReviewed(id: id, at: now)
            }
        }
        companion.start()
        self.companion = companion
        wirePlugins()
        pluginManager.startAll()
        startIdleSleepScheduler()
    }

    deinit {
        idleSleepTask?.cancel()
        activeIdleSleepTask?.cancel()
        pluginFollowUpTask?.cancel()
    }

    var openingLineForTests: String { openingLine }
    var pluginFollowUpContextForTests: String { pluginFollowUpContext }

    func presentPluginBubbleForTests(
        title: String,
        text: String,
        sourceText: String?,
        copyText: String?,
        onCancel: (() -> Void)? = nil
    ) {
        presentPluginBubble(title: title, text: text, sourceText: sourceText, copyText: copyText, onCancel: onCancel)
    }

    func submitPluginFollowUpForTests(_ text: String) {
        submitPluginFollowUp(text)
    }

    func silenceForStealthForTests() {
        silenceForStealth()
    }

    func waitForPluginFollowUpForTests() async {
        await pluginFollowUpTask?.value
    }

    static func prompt(opening: String, typed: String) -> String {
        opening.isEmpty ? typed : "（桌宠刚说：\(opening)）\n用户接着说：\(typed)"
    }

    private func submitFromHUD(_ text: String) {
        let line = openingLine
        openingLine = ""
        chat?.submit(Self.prompt(opening: line, typed: text))
    }

    private func submitPluginFollowUp(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if streamStatelessForTests == nil, container?.settings.hasUsableModel != true {
            showOnboarding()
            return
        }
        pluginFollowUpTask?.cancel()
        let previous = pluginFollowUpContext
        let source = pluginFollowUpSource
        desktop.setChatting(true)
        pluginFollowUpTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.pluginFollowUpTask = nil }
            let request = Self.pluginFollowUpRequest(previous: previous, source: source, followUp: trimmed)
            var accumulated = ""
            do {
                for try await chunk in self.statelessPluginStream(request) {
                    if Task.isCancelled { return }
                    guard case .text(let piece) = chunk, !piece.isEmpty else { continue }
                    accumulated += piece
                    let display = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.pluginFollowUpContext = display
                    self.hud?.updatePluginOutput(
                        text: display.isEmpty ? "Pinker 正在思考…" : display,
                        sourceText: source,
                        copyText: display.isEmpty ? nil : display
                    )
                }
                self.desktop.setChatting(false)
            } catch is CancellationError {
                self.desktop.setChatting(false)
            } catch {
                self.desktop.setChatting(false)
                self.desktop.noteFailure()
                self.hud?.updatePluginOutput(
                    text: "这次没能说完",
                    sourceText: source,
                    copyText: nil
                )
            }
        }
    }

    private func statelessPluginStream(_ request: LLMRequest) -> AsyncThrowingStream<LLMOutputChunk, Error> {
        if let override = streamStatelessForTests {
            return override(request)
        }
        guard let container else {
            return AsyncThrowingStream { $0.finish(throwing: ChatExperienceError.memoryUnavailable) }
        }
        return container.streamStatelessLLM(request)
    }

    private static func pluginFollowUpRequest(previous: String, source: String?, followUp: String) -> LLMRequest {
        var context = previous
        if let source, !source.isEmpty {
            context = "【原文】\n\(source)\n\n【先前输出】\n\(previous)"
        }
        return LLMRequest(
            messages: [
                .system("你是 Pinker。请根据先前的插件输出无痕回答用户追问，只围绕当前气泡内容，不要把对话当作需要长期记住的资料。"),
                .user("\(context)\n\n【用户追问】\n\(followUp)"),
            ],
            tools: []
        )
    }

    func setSystemPaused(_ paused: Bool) {
        systemPaused = paused
        if paused {
            silenceForStealth()
        }
    }

    func showCaptureNotice(_ summary: String, onUndo: (() -> Void)?) {
        hud?.showCaptureNotice(summary, onUndo: onUndo)
    }

    func startIdleSleepScheduler(interval: Duration = .seconds(300)) {
        idleSleepTask?.cancel()
        idleSleepTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled else { return }
                await self.runIdleSleepTick()
            }
        }
    }

    func stopIdleSleepScheduler() {
        idleSleepTask?.cancel()
        idleSleepTask = nil
        cancelIdleSleepRun()
    }

    func cancelIdleSleepRun() {
        activeIdleSleepTask?.cancel()
        activeIdleSleepTask = nil
        idleConsolidating = false
        settingsModel?.consolidating = false
    }

    private func resolvedSleepConfig() -> (enabled: Bool, journal: Bool)? {
        if let settings = settingsModel {
            return (settings.sleepEnabled, settings.writeDailyJournal)
        }
        guard let defaults = container?.defaults else { return nil }
        let enabled = defaults.bool(forKey: ModelPreferenceKey.sleepEnabled)
        let journal = defaults.bool(forKey: ModelPreferenceKey.sleepJournal)
        return (enabled, journal)
    }

    func runIdleSleepTick() async {
        guard !systemPaused, !desktop.focusHidden, !idleConsolidating,
              let config = resolvedSleepConfig(), config.enabled else { return }
        if settingsModel?.consolidating == true { return }
        if autoConsolidateForTests == nil, container == nil { return }

        idleConsolidating = true
        settingsModel?.consolidating = true
        defer {
            idleConsolidating = false
            settingsModel?.consolidating = false
            activeIdleSleepTask = nil
        }

        let task = Task { [weak self] () throws -> SleepConsolidationResult in
            if let override = self?.autoConsolidateForTests {
                return try await override()
            }
            guard let container = self?.container else { return .disabled }
            return try await container.consolidateAutomatically(
                enabled: config.enabled,
                journal: config.journal,
                shouldContinue: { [weak self] in
                    await MainActor.run {
                        guard let self else { return false }
                        return !self.systemPaused && !self.desktop.focusHidden && self.resolvedSleepConfig()?.enabled == true
                    }
                }
            )
        }
        activeIdleSleepTask = task
        let result = try? await task.value
        guard !Task.isCancelled, !task.isCancelled,
              !systemPaused, !desktop.focusHidden,
              resolvedSleepConfig()?.enabled == true else { return }
        if let result, case .completed = result {
            await memoryBook?.loadAll()
        }
    }

    private func wirePlugins() {
        pluginManager.updateHooks(PluginHostHooks(
            isStealthHidden: { [weak self] in self?.desktop.focusHidden ?? false },
            isSystemPaused: { [weak self] in self?.systemPaused ?? false },
            hasUsableModel: { [weak self] in self?.container?.settings.hasUsableModel == true },
            requestModelOnboarding: { [weak self] in self?.showOnboarding() },
            presentBubble: { [weak self] title, text, sourceText, copyText, onCancel in
                self?.presentPluginBubble(title: title, text: text, sourceText: sourceText, copyText: copyText, onCancel: onCancel)
            },
            updateBubble: { [weak self] text, sourceText, copyText in
                self?.updatePluginBubble(text: text, sourceText: sourceText, copyText: copyText)
            },
            presentSelectionPrompt: { [weak self] title, selectedText, prompts, onSelectPrompt, onSubmitCustom, onCancel in
                self?.presentSelectionPromptBubble(
                    title: title,
                    selectedText: selectedText,
                    prompts: prompts,
                    onSelectPrompt: onSelectPrompt,
                    onSubmitCustom: onSubmitCustom,
                    onCancel: onCancel
                )
            },
            updateQuickPrompts: { [weak self] prompts in
                self?.hud?.updateQuickPrompts(prompts)
            },
            dismissBubble: { [weak self] in
                self?.hud?.dismiss()
            },
            setPetBusy: { [weak self] busy in
                self?.desktop.setChatting(busy)
            },
            triggerPetFailure: { [weak self] in
                self?.desktop.noteFailure()
            },
            setPetFileDropHandler: { [weak self] handler in
                self?.desktop.overlayPanel?.onFilesDropped = handler
            },
            petOverlayPanel: { [weak self] in
                self?.desktop.overlayPanel
            },
            streamLLM: { [weak self] request in
                guard let container = self?.container else {
                    return AsyncThrowingStream { $0.finish(throwing: ChatExperienceError.memoryUnavailable) }
                }
                return container.streamStatelessLLM(request)
            }
        ))
    }

    private func presentSelectionPromptBubble(
        title: String,
        selectedText: String,
        prompts: [QuickPromptItem],
        onSelectPrompt: @escaping @MainActor (QuickPromptItem) -> Void,
        onSubmitCustom: @escaping @MainActor (String) -> Void,
        onCancel: (() -> Void)?
    ) {
        pluginFollowUpContext = selectedText
        pluginFollowUpSource = selectedText
        guard !systemPaused, !desktop.focusHidden, let hud, let overlay = desktop.overlayPanel else { return }
        desktop.setChatting(true)
        desktop.dismissCompanion()
        hud.presentSelectionPrompt(
            above: overlay,
            title: title,
            selectedText: selectedText,
            prompts: prompts,
            onSelectPrompt: onSelectPrompt,
            onSubmitCustom: onSubmitCustom,
            onCancel: onCancel
        )
    }

    private func presentPluginBubble(
        title: String,
        text: String,
        sourceText: String?,
        copyText: String?,
        onCancel: (() -> Void)?
    ) {
        pluginFollowUpContext = copyText ?? text
        pluginFollowUpSource = sourceText
        guard !systemPaused, !desktop.focusHidden, let hud, let overlay = desktop.overlayPanel else { return }
        desktop.dismissCompanion()
        hud.presentPluginOutput(
            above: overlay,
            title: title,
            text: text,
            sourceText: sourceText,
            copyText: copyText,
            onCancel: { [weak self] in
                self?.pluginFollowUpTask?.cancel()
                onCancel?()
            }
        )
    }

    private func updatePluginBubble(text: String, sourceText: String?, copyText: String?) {
        guard !systemPaused, !desktop.focusHidden, let hud else { return }
        pluginFollowUpContext = copyText ?? text
        if let sourceText { pluginFollowUpSource = sourceText }
        hud.updatePluginOutput(text: text, sourceText: sourceText, copyText: copyText)
    }

    private func silenceForStealth() {
        chat?.cancel()
        pluginFollowUpTask?.cancel()
        pluginFollowUpTask = nil
        pluginFollowUpContext = ""
        pluginFollowUpSource = nil
        pluginManager.interruptAll()
        cancelIdleSleepRun()
        hud?.dismiss()
        desktop.dismissCompanion()
        desktop.setChatting(false)
    }

    func openTextInput(preface: String = "") {
        guard !systemPaused, !desktop.focusHidden, let hud, let overlay = desktop.overlayPanel else { return }
        openingLine = preface
        desktop.setChatting(true)
        desktop.dismissCompanion()
        hud.present(above: overlay, preface: preface)
    }

    func openManagement() {
        guard let container else {
            showReply(startupNote.isEmpty ? "记忆目录还不能用" : startupNote)
            return
        }
        let wired = connect(container)
        if management == nil {
            let memory = wired.memory
            let settings = wired.settings
            let plugins = pluginManager
            management = ManagementWindowController(activation: NSAppActivation()) {
                NSHostingView(rootView: ManagementRootView(memory: memory, settings: settings, plugins: plugins))
            }
            Task { await self.refreshSleepHint() }
        }
        management?.open()
    }

    @discardableResult
    func setContainer(_ container: AppContainer) {
        self.container = container
    }

    private func refreshDueReminders(at now: Date) async {
        guard let memory = container?.memory else { return }
        if let todo = (try? await memory.dueItems(at: now))?.first {
            cachedDueTodo = (todo.id, todo.title)
        } else {
            cachedDueTodo = nil
        }
        if let card = (try? await memory.dueCards(at: now, limit: 1))?.first {
            cachedDueReview = (card.id, card.topic)
        } else {
            cachedDueReview = nil
        }
    }

    func connect(_ container: AppContainer) -> (memory: MemoryBookModel, settings: SettingsModel) {
        self.container = container
        if let memoryBook, let settingsModel {
            return (memoryBook, settingsModel)
        }
        let memory = container.makeMemoryBook()
        memory.reveal = { NSWorkspace.shared.open($0) }
        let settings = SettingsModel(
            models: container.settings,
            defaults: container.defaults,
            petName: { [weak self] in self?.desktop.petName ?? "" },
            loginEnabled: { [weak self] in self?.desktop.loginEnabled ?? false },
            setLoginEnabled: { [weak self] in self?.desktop.setLoginEnabled($0) },
            importPack: { [weak self] in self?.desktop.choosePack() },
            useBuiltInPack: { [weak self] in self?.desktop.useBuiltIn() },
            runSleepNow: { [weak self] in await self?.consolidateNow() },
            loadDiagnostics: { [weak self] in
                guard let self else {
                    return DiagnosticReport.make(
                        accessibilityTrusted: false,
                        baseURL: nil
                    )
                }
                return await self.liveDiagnostics()
            }
        )
        memoryBook = memory
        settings.onSleepEnabledChanged = { [weak self] enabled in
            if !enabled { self?.cancelIdleSleepRun() }
        }
        settingsModel = settings
        return (memory, settings)
    }

    func refreshSleepHint() async {
        guard let container, let settingsModel else { return }
        do {
            let estimate = try await container.pendingSleepEstimate(
                enabled: settingsModel.sleepEnabled,
                journal: settingsModel.writeDailyJournal
            )
            if estimate.turnCount == 0 {
                settingsModel.sleepHint = "目前没有待整理的新对话。"
            } else {
                settingsModel.sleepHint = "待整理 \(estimate.turnCount) 轮对话，大约 \(estimate.estimatedTokens) 个 Token。"
            }
        } catch {
            settingsModel.sleepHint = "暂时无法估算待整理的对话。"
        }
    }

    private func consolidateNow() async {
        guard let container, let settingsModel else { return }
        guard container.hasCloudSleepConsent() else {
            settingsModel.setSleepEnabled(false)
            settingsModel.showPrivacyNotice = true
            return
        }
        if settingsModel.consolidating {
            let text = Self.sleepMessage(.busy)
            settingsModel.sleepHint = text
            showReply(text)
            return
        }
        settingsModel.consolidating = true
        defer { settingsModel.consolidating = false }
        await refreshSleepHint()
        do {
            let result = try await container.consolidateNow(
                enabled: settingsModel.sleepEnabled,
                journal: settingsModel.writeDailyJournal
            )
            await memoryBook?.loadAll()
            let text = Self.sleepMessage(result)
            settingsModel.sleepHint = text
            showReply(text)
        } catch {
            let text = "整理中途出错：\(error.localizedDescription)（已完成部分已保留，可稍后重试）。"
            settingsModel.sleepHint = text
            showReply(text)
        }
    }

    private static func sleepMessage(_ result: SleepConsolidationResult) -> String {
        switch result {
        case .disabled:
            return "睡眠整理还没开启。"
        case .skippedNotIdleOrUnplugged:
            return "现在不空闲或没有插电，没有整理。"
        case .nothingToConsolidate:
            return "没有新的对话需要整理。"
        case .busy:
            return "正在整理，请稍等。"
        case .completed(let report):
            let status = report.partialFailure == nil ? "整理完成" : "整理部分完成"
            var text = "\(status)：更新了 \(report.aboutEntriesWritten) 条「关于我」。"
            if report.reviewCardsAdded > 0 || report.reviewCardsMerged > 0 {
                text += "补了 \(report.reviewCardsAdded) 张复习卡，合并了 \(report.reviewCardsMerged) 张重复卡。"
            }
            if report.partialFailure != nil {
                text += "整理进度保存遇到异常，可稍后重试。"
            }
            if report.summarized { text += "核心印象的摘要已更新。" }
            if report.journalWritten { text += "写了一篇短日记。" }
            return text
        }
    }

    func revealMemory() {
        guard let container else { return }
        NSWorkspace.shared.open(container.memoryDirectory)
    }

    private func showReply(_ text: String) {
        guard !systemPaused, surface.showReply(text), let hud, let overlay = desktop.overlayPanel else { return }
        hud.setReply(text)
        hud.presentReply(above: overlay)
    }

    private func showOnboarding() {
        guard let container else { return }
        let host = NSHostingController(rootView: KeyOnboardingSheet(model: container.settings) { [weak self] in
            self?.onboarding?.orderOut(nil)
        })
        let window = NSWindow(contentViewController: host)
        window.title = "连接模型"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        onboarding = window
    }

    private func liveDiagnostics() async -> DiagnosticReport {
        let base = container.flatMap { URL(string: $0.settings.baseURL) }
        return DiagnosticReport.make(
            accessibilityTrusted: AXIsProcessTrusted(),
            baseURL: base
        )
    }
}

private enum ChatExperienceError: LocalizedError {
    case memoryUnavailable
    var errorDescription: String? { "记忆目录还不能用" }
}
