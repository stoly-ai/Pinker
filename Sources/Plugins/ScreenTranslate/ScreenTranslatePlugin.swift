import AppKit
import Foundation
import SwiftUI

/// 官方插件：划区截屏英译中（默认快捷键 ⌥S）。
@MainActor
final class ScreenTranslatePlugin: PixelPetPlugin {
    static let pluginID = "com.pixelpet.plugin.screen-translate"

    let manifest = PluginManifest(
        id: ScreenTranslatePlugin.pluginID,
        name: "划区英译中",
        version: "1.0.0",
        summary: "按下快捷键拖动框选屏幕文字，本地 OCR 识别并实时翻译成中文显示在桌宠气泡中",
        actionTitle: "划区翻译",
        iconName: "character.book.closed",
        defaultEnabled: true,
        requiredPermissions: [.screenRecording],
        defaultHotkey: .optionS
    )

    private(set) var isRunning = false

    private weak var context: PluginHostContext?
    private let selector: any ScreenRegionSelecting
    private let ocr: any ScreenTextCapturing
    private let translator: LLMTranslationService
    private let permissionCheck: @MainActor () -> Bool
    private let requestPermission: @MainActor () -> Void
    private var activeTask: Task<Void, Never>?

    init(
        selector: any ScreenRegionSelecting = ScreenSelectionOverlayController(),
        ocr: any ScreenTextCapturing = ScreenCaptureKitOCR(),
        translator: LLMTranslationService = LLMTranslationService(),
        permissionCheck: @escaping @MainActor () -> Bool = { PluginPermission.screenRecording.isGranted },
        requestPermission: @escaping @MainActor () -> Void = { PluginPermission.screenRecording.requestAccess() }
    ) {
        self.selector = selector
        self.ocr = ocr
        self.translator = translator
        self.permissionCheck = permissionCheck
        self.requestPermission = requestPermission
    }

    func activate(context: PluginHostContext) {
        self.context = context
    }

    func deactivate() {
        interrupt()
        context = nil
    }

    func interrupt() {
        cancelActiveFlow()
    }

    func trigger() {
        guard let context else { return }
        guard !context.isStealthHidden, !context.isSystemPaused else { return }

        if isRunning {
            cancelActiveFlow()
            return
        }

        if !permissionCheck() {
            context.presentBubble(
                title: "划区英译中",
                text: "需要先开启「屏幕录制」权限才能框选识字。已为你打开系统设置，授权后请重新触发（如刚授权可能需要重启 PixelPet）。",
                sourceText: nil,
                copyText: nil,
                onCancel: nil
            )
            requestPermission()
            return
        }

        if !context.hasUsableModel {
            context.requestModelOnboarding()
            return
        }

        isRunning = true
        activeTask = Task { @MainActor [weak self] in
            await self?.runFlow(context: context)
        }
    }

    func cancelActiveFlow() {
        selector.cancel()
        activeTask?.cancel()
        activeTask = nil
        if isRunning {
            isRunning = false
            context?.setPetBusy(false)
        }
    }

    private func runFlow(context: PluginHostContext) async {
        defer {
            isRunning = false
            activeTask = nil
        }

        // 1. 进入全屏框选
        guard let selection = await selector.selectRegion(), !Task.isCancelled else {
            return
        }

        // 等待遮罩完全消失一帧再截屏，避免拍到半透明层。
        try? await Task.sleep(for: .milliseconds(60))
        guard !Task.isCancelled else { return }

        // 2. 桌宠进入思考态并弹出气泡
        context.setPetBusy(true)
        context.presentBubble(
            title: "划区英译中",
            text: "正在识别选区文字…",
            sourceText: nil,
            copyText: nil,
            onCancel: { [weak self] in
                self?.cancelActiveFlow()
            }
        )

        // 3. 截屏 + 本地 OCR
        let recognizedText: String
        do {
            recognizedText = try await ocr.captureAndRecognizeText(in: selection)
        } catch is CancellationError {
            context.setPetBusy(false)
            return
        } catch let error as ScreenOCRError {
            context.setPetBusy(false)
            context.updateBubble(
                text: error.localizedDescription,
                sourceText: nil,
                copyText: nil
            )
            if error != .noTextDetected {
                context.triggerPetFailure()
            }
            return
        } catch {
            context.setPetBusy(false)
            context.updateBubble(
                text: "识别失败：\(error.localizedDescription)",
                sourceText: nil,
                copyText: nil
            )
            context.triggerPetFailure()
            return
        }

        guard !Task.isCancelled else {
            context.setPetBusy(false)
            return
        }

        // 4. 流式英译中并渲染到聊天气泡
        context.updateBubble(
            text: "正在翻译…",
            sourceText: recognizedText,
            copyText: nil
        )

        var translated = ""
        do {
            let stream = translator.translateToChinese(recognizedText) { request in
                // 在主线程通过宿主上下文获取流
                AsyncThrowingStream { continuation in
                    Task { @MainActor in
                        let inner = context.streamLLM(request)
                        do {
                            for try await chunk in inner {
                                continuation.yield(chunk)
                            }
                            continuation.finish()
                        } catch {
                            continuation.finish(throwing: error)
                        }
                    }
                }
            }

            for try await piece in stream {
                if Task.isCancelled { break }
                translated += piece
                let display = translated.trimmingCharacters(in: .whitespacesAndNewlines)
                context.updateBubble(
                    text: display.isEmpty ? "正在翻译…" : display,
                    sourceText: recognizedText,
                    copyText: display.isEmpty ? nil : display
                )
            }

            let finalResult = translated.trimmingCharacters(in: .whitespacesAndNewlines)
            if finalResult.isEmpty, !Task.isCancelled {
                context.updateBubble(
                    text: "翻译结果为空，请稍后重试。",
                    sourceText: recognizedText,
                    copyText: nil
                )
            }
            context.setPetBusy(false)
        } catch is CancellationError {
            context.setPetBusy(false)
        } catch {
            context.setPetBusy(false)
            context.updateBubble(
                text: "翻译失败：\(error.localizedDescription)",
                sourceText: recognizedText,
                copyText: nil
            )
            context.triggerPetFailure()
        }
    }
}
