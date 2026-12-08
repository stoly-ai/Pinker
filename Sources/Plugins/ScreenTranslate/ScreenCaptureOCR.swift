import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit
import Vision

enum ScreenOCRError: LocalizedError, Equatable {
    case permissionDenied
    case displayNotFound
    case captureFailed(String)
    case noTextDetected

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "需要「屏幕录制」权限才能框选识字，请在系统设置开启后重试。"
        case .displayNotFound:
            return "未找到选区所在的显示器，请重新框选。"
        case .captureFailed(let detail):
            return "截屏失败：\(detail)"
        case .noTextDetected:
            return "选区内没有识别到可翻译的文字。"
        }
    }
}

protocol ScreenTextCapturing: Sendable {
    func captureAndRecognizeText(in selection: ScreenSelectionResult) async throws -> String
}

/// OCR 文本后处理：合并英文断词换行、清理多余空白并保留自然段落。
enum OCRTextNormalizer {
    static func normalize(_ rawLines: [String]) -> String {
        let trimmed = rawLines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !trimmed.isEmpty else { return "" }

        var result = ""
        for line in trimmed {
            if result.isEmpty {
                result = line
                continue
            }
            if result.hasSuffix("-"), !result.hasSuffix("--"),
               let firstScalar = line.unicodeScalars.first,
               CharacterSet.letters.contains(firstScalar) {
                result.removeLast()
                result += line
            } else {
                result += "\n" + line
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 基于 ScreenCaptureKit (macOS 14+) 截屏 + Apple Vision 本地离线 OCR。
struct ScreenCaptureKitOCR: ScreenTextCapturing {
    func captureAndRecognizeText(in selection: ScreenSelectionResult) async throws -> String {
        let image = try await captureImage(in: selection)
        let lines = try recognizeLines(in: image)
        let normalized = OCRTextNormalizer.normalize(lines)
        guard !normalized.isEmpty else {
            throw ScreenOCRError.noTextDetected
        }
        return normalized
    }

    private func captureImage(in selection: ScreenSelectionResult) async throws -> CGImage {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw ScreenOCRError.captureFailed(error.localizedDescription)
        }

        guard let display = content.displays.first(where: { $0.displayID == selection.displayID }) else {
            throw ScreenOCRError.displayNotFound
        }

        // 排除 PixelPet 自身窗口（如桌宠/气泡/遮罩残影），只截取底层内容。
        let myPID = ProcessInfo.processInfo.processIdentifier
        let excludedWindows = content.windows.filter { $0.owningApplication?.processID == myPID }
        let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)

        let config = SCStreamConfiguration()
        config.sourceRect = selection.displayLocalRect
        config.width = max(1, Int((selection.displayLocalRect.width * selection.scaleFactor).rounded()))
        config.height = max(1, Int((selection.displayLocalRect.height * selection.scaleFactor).rounded()))
        config.showsCursor = false
        config.scalesToFit = false

        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw ScreenOCRError.captureFailed(error.localizedDescription)
        }
    }

    private func recognizeLines(in cgImage: CGImage) throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US", "zh-Hans"]
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        let observations = request.results ?? []
        return observations.compactMap { $0.topCandidates(1).first?.string }
    }
}
