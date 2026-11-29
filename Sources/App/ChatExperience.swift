import AppKit
import ApplicationServices
import AVFoundation
import Speech
import SwiftUI

@MainActor
final class ChatExperience {
    let desktop: PetDesktopController
    let hotkeys: HotkeyHub
    private var container: AppContainer?
    private var chat: ChatTurnController?
    private var voice: VoiceChatCoordinator?
    private var management: ManagementWindowController?
    private var onboarding: NSWindow?
    private var hud: BubbleHUDPanel?
    private var startupNote = ""

    init(desktop: PetDesktopController, hotkeys: HotkeyHub) {
        self.desktop = desktop
        self.hotkeys = hotkeys
    }

    func start() {
        guard chat == nil else { return }
        let speaker = SystemChineseSpeaker()
        let tts = StreamingTTSQueue(speaker: speaker)
        do {
            container = try AppContainer.live()
        } catch {
            startupNote = "记忆目录还不能用"
        }
        let turn = ChatTurnController(tts: tts) { [weak self] text, incognito in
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
        turn.onAudible = { [weak self] audible in self?.desktop.suppressMonitorAudio(audible) }
        chat = turn
        let capture = MicrophoneCapture()
        let provider = AppleSpeechToTextProvider()
        provider.allowAppleCloud = { [weak self] in self?.container?.settings.allowAppleCloud ?? false }
        let voice = VoiceChatCoordinator(
            provider: provider, capture: capture, clock: SystemVoiceClock(), cue: ToneMicCue(), tts: tts
        )
        voice.onBargeIn = { [weak turn] in turn?.cancel() }
        voice.onTranscript = { [weak turn] text in turn?.submit(text) }
        voice.onFallback = { [weak self] message in
            self?.showReply(message)
            self?.openTextInput()
        }
        voice.send = { [weak self] event in self?.desktop.send(event) }
        self.voice = voice
        hud = BubbleHUDPanel { [weak turn] text in turn?.submit(text) }
        hud?.onCancel = { [weak turn] in turn?.cancel() }
        desktop.onDoubleClick = { [weak self] in self?.openTextInput() }
        hotkeys.registerForLaunch()
        hotkeys.addListener { [weak self] shortcut, edge in
            guard let self, !self.desktop.focusHidden else { return }
            switch (shortcut, edge) {
            case (.textInput, .pressed): self.openTextInput()
            case (.pushToTalk, .pressed): Task { await self.voice?.beginTalking() }
            case (.pushToTalk, .released): Task { await self.voice?.endTalking() }
            default: break
            }
        }
    }

    func openTextInput() {
        guard !desktop.focusHidden, let hud, let overlay = desktop.overlayPanel else { return }
        hud.present(above: overlay)
    }

    func openManagement() {
        guard let container else {
            showReply(startupNote.isEmpty ? "记忆目录还不能用" : startupNote)
            return
        }
        if management == nil {
            let memory = MemoryBookModel(store: container.memory, memoryDirectory: container.memoryDirectory)
            memory.reveal = { NSWorkspace.shared.open($0) }
            let settings = SettingsModel(
                models: container.settings,
                petName: { [weak self] in self?.desktop.petName ?? "" },
                loginEnabled: { [weak self] in self?.desktop.loginEnabled ?? false },
                setLoginEnabled: { [weak self] in self?.desktop.setLoginEnabled($0) },
                importPack: { [weak self] in self?.desktop.choosePack() },
                useBuiltInPack: { [weak self] in self?.desktop.useBuiltIn() },
                runSleepNow: {},
                loadDiagnostics: { [weak self] in
                    guard let self else {
                        return DiagnosticReport.make(
                            microphone: .unknown, speech: .unknown, route: .blocked(.unavailable),
                            accessibilityTrusted: false, hotkeys: "尚未注册", baseURL: nil)
                    }
                    return await self.liveDiagnostics()
                }
            )
            management = ManagementWindowController(activation: NSAppActivation()) {
                NSHostingView(rootView: ManagementRootView(memory: memory, settings: settings))
            }
        }
        management?.open()
    }

    func revealMemory() {
        guard let container else { return }
        NSWorkspace.shared.open(container.memoryDirectory)
    }

    private func showReply(_ text: String) {
        guard let hud, let overlay = desktop.overlayPanel else { return }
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
        let provider = AppleSpeechToTextProvider()
        provider.allowAppleCloud = { [weak self] in self?.container?.settings.allowAppleCloud ?? false }
        let facts = await provider.runtimeFacts()
        let base = container.flatMap { URL(string: $0.settings.baseURL) }
        return DiagnosticReport.make(
            microphone: facts.microphone, speech: facts.speech, route: SpeechRoutePlanner.plan(facts),
            accessibilityTrusted: AXIsProcessTrusted(), hotkeys: hotkeys.statusText, baseURL: base
        )
    }
}

private enum ChatExperienceError: LocalizedError {
    case memoryUnavailable
    var errorDescription: String? { "记忆目录还不能用" }
}
