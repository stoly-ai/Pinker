import AppKit
import ApplicationServices
import SwiftUI

/// 彻底隐身时收起气泡，不打断正在打的字以外的文字聊天入口。
@MainActor
final class ChatSurface {
    private(set) var focusHidden = false
    private(set) var bubbleText: String?
    var onEnterStealth: () -> Void = {}
    var onTextInput: () -> Void = {}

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

    func handle(_ shortcut: HotkeyManager.Shortcut, _ edge: HotkeyManager.Edge) {
        guard !focusHidden else { return }
        if shortcut == .textInput, edge == .pressed { onTextInput() }
    }
}

@MainActor
final class ChatExperience {
    let desktop: PetDesktopController
    let hotkeys: HotkeyHub
    private let surface = ChatSurface()
    private var container: AppContainer?
    private var chat: ChatTurnController?
    private var companion: CompanionScheduler?
    private var openingLine = ""
    private var management: ManagementWindowController?
    private var memoryBook: MemoryBookModel?
    private var settingsModel: SettingsModel?
    private var onboarding: NSWindow?
    private var hud: BubbleHUDPanel?
    private var startupNote = ""

    init(desktop: PetDesktopController, hotkeys: HotkeyHub) {
        self.desktop = desktop
        self.hotkeys = hotkeys
    }

    func start() {
        guard chat == nil else { return }
        do {
            container = try AppContainer.live()
        } catch {
            startupNote = "记忆目录还不能用"
        }
        let turn = ChatTurnController { [weak self] text, incognito in
            guard let self, let container = self.container else {
                return AsyncThrowingStream { $0.finish(throwing: ChatExperienceError.memoryUnavailable) }
            }
            return container.reply(to: text, incognito: incognito)
        }
        turn.incognito = { [weak self] in self?.desktop.incognito ?? false }
        turn.needsOnboarding = { [weak self] in self?.container?.settings.hasUsableModel != true }
        turn.onNeedsOnboarding = { [weak self] in self?.showOnboarding() }
        turn.send = { [weak self] event in self?.desktop.send(event) }
        turn.onVisibleText = { [weak self] text in self?.showReply(text) }
        turn.onFailure = { [weak self] in self?.desktop.noteFailure() }
        chat = turn
        hud = BubbleHUDPanel { [weak self] text in self?.submitFromHUD(text) }
        hud?.onCancel = { [weak turn] in turn?.cancel() }
        desktop.onDoubleClick = { [weak self] in self?.openTextInput() }
        desktop.onFocusHidden = { [weak self] hidden in
            self?.surface.setFocusHidden(hidden)
        }
        surface.onEnterStealth = { [weak self] in self?.silenceForStealth() }
        surface.onTextInput = { [weak self] in self?.openTextInput() }
        let companion = CompanionScheduler(
            desktop: desktop,
            defaults: container?.defaults ?? .standard
        ) { [weak self] in
            if let pace = self?.settingsModel?.companionPace { return pace }
            let raw = self?.container?.defaults.string(forKey: ModelPreferenceKey.companionPace) ?? ""
            return CompanionPace(rawValue: raw) ?? .quiet
        }
        companion.onOpenChat = { [weak self] line in self?.openTextInput(preface: line) }
        companion.start()
        self.companion = companion
        hotkeys.registerForLaunch()
        hotkeys.addListener { [weak self] shortcut, edge in
            self?.surface.handle(shortcut, edge)
        }
    }

    static func prompt(opening: String, typed: String) -> String {
        opening.isEmpty ? typed : "（桌宠刚说：\(opening)）\n用户接着说：\(typed)"
    }

    private func submitFromHUD(_ text: String) {
        let line = openingLine
        openingLine = ""
        chat?.submit(Self.prompt(opening: line, typed: text))
    }

    private func silenceForStealth() {
        chat?.cancel()
        hud?.dismiss()
        desktop.dismissCompanion()
    }

    func openTextInput(preface: String = "") {
        guard !desktop.focusHidden, let hud, let overlay = desktop.overlayPanel else { return }
        openingLine = preface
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
            management = ManagementWindowController(activation: NSAppActivation()) {
                NSHostingView(rootView: ManagementRootView(memory: memory, settings: settings))
            }
            Task { await self.refreshSleepHint() }
        }
        management?.open()
    }

    @discardableResult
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
            summonEnabled: { [weak self] in self?.desktop.desktopSummonEnabled ?? true },
            setSummonEnabled: { [weak self] in self?.desktop.setDesktopSummonEnabled($0) },
            runSleepNow: { [weak self] in await self?.consolidateNow() },
            loadDiagnostics: { [weak self] in
                guard let self else {
                    return DiagnosticReport.make(accessibilityTrusted: false, hotkeys: "尚未注册", baseURL: nil)
                }
                return await self.liveDiagnostics()
            }
        )
        memoryBook = memory
        settingsModel = settings
        return (memory, settings)
    }

    func refreshSleepHint() async {
        guard let container, let settingsModel else { return }
        do {
            let estimate = try await container.pendingSleepEstimate(
                enabled: settingsModel.sleepEnabled,
                localOnly: settingsModel.localOllamaOnly,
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
                localOnly: settingsModel.localOllamaOnly,
                journal: settingsModel.writeDailyJournal
            )
            await memoryBook?.reloadProposals()
            await memoryBook?.reloadChanges()
            let text = Self.sleepMessage(result)
            settingsModel.sleepHint = text
            showReply(text)
        } catch {
            let text = "整理没有完成，没有写入。"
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
        case .rejectedRemoteEndpoint:
            return "已开启仅本地整理，当前地址不是本机，没有发送。"
        case .completed(let report):
            var text = "整理完成：写入 \(report.cardsWritten) 张记忆卡，\(report.proposalsFiled) 条待确认。"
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
        guard surface.showReply(text), let hud, let overlay = desktop.overlayPanel else { return }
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
            accessibilityTrusted: AXIsProcessTrusted(), hotkeys: hotkeys.statusText, baseURL: base
        )
    }
}

private enum ChatExperienceError: LocalizedError {
    case memoryUnavailable
    var errorDescription: String? { "记忆目录还不能用" }
}
