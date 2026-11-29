import CryptoKit
import Foundation

struct DiagnosticReport: Equatable {
    var microphone: String
    var speech: String
    var offlineModel: String
    var accessibility: String
    var hotkeys: String
    var network: String
    var voiceDownloadHint: String

    static let voiceHint = "系统设置 → 辅助功能 → 朗读内容，可下载增强中文音色。"

    static func make(microphone: SpeechPermission, speech: SpeechPermission, route: SpeechAvailability,
                     accessibilityTrusted: Bool, hotkeys: String, baseURL: URL?) -> DiagnosticReport {
        DiagnosticReport(
            microphone: label("麦克风", microphone),
            speech: label("语音识别", speech),
            offlineModel: modelLabel(route),
            accessibility: accessibilityTrusted ? "辅助功能已授权" : "辅助功能未授权",
            hotkeys: hotkeys,
            network: networkLabel(baseURL),
            voiceDownloadHint: voiceHint
        )
    }

    private static func label(_ name: String, _ permission: SpeechPermission) -> String {
        let state: String
        switch permission {
        case .authorized: state = "已授权"
        case .denied: state = "已拒绝"
        case .restricted: state = "受限"
        case .notDetermined: state = "还没询问"
        case .unknown: state = "未知"
        }
        return "\(name)\(state)"
    }

    private static func modelLabel(_ route: SpeechAvailability) -> String {
        switch route {
        case .ready(.nativeOffline): "离线中文模型已安装"
        case .ready(.legacyOnDevice): "旧版离线中文识别可用"
        case .ready(.legacyAppleCloud): "将使用苹果在线识别，单次约 1 分钟"
        case .blocked(.permission): "还不能确认离线模型"
        case .blocked(.offlineModel), .blocked(.cloudConsent): "没有离线中文模型"
        case .blocked(.unavailable): "语音模型不可用"
        }
    }

    private static func networkLabel(_ url: URL?) -> String {
        guard let url else { return "还没有模型地址" }
        let host = url.host ?? ""
        if url.scheme == "http" {
            if host == "127.0.0.1" || host == "localhost" {
                return "本机 HTTP，不经过 ATS"
            }
            return "非本机 HTTP 可能被 ATS 拦截。局域网 Ollama 还需本地网络权限。"
        }
        return "HTTPS 地址"
    }
}

enum MemoryMaintenanceCopy {
    static let uninstall = """
    完整卸载请先退出 PixelPet，再删除「Application Support/PixelPet/Memory」和「Application Support/PixelPet/Runtime」，并在系统设置的登录项里移除 PixelPet。API Key 在钥匙串里的 PixelPet 项中，需要时再手动删除。
    """
}

enum CoreMemorySections {
    static func split(_ markdown: String) -> (pinned: String, summary: String) {
        (inner(markdown, MarkdownMemoryStore.pinnedStart, MarkdownMemoryStore.pinnedEnd),
         inner(markdown, MarkdownMemoryStore.summaryStart, MarkdownMemoryStore.summaryEnd))
    }

    static func join(pinned: String, summary: String) -> String {
        """
        \(MarkdownMemoryStore.pinnedStart)
        \(pinned)
        \(MarkdownMemoryStore.pinnedEnd)

        \(MarkdownMemoryStore.summaryStart)
        \(summary)
        \(MarkdownMemoryStore.summaryEnd)
        """
    }

    private static func inner(_ markdown: String, _ start: String, _ end: String) -> String {
        guard let range = try? CoreMemoryDocument.innerRange(markdown, start, end) else { return "" }
        return String(markdown[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum CoreMemoryEditError: Error {
    case markersBroken
    case conflict
}

enum CoreMemoryDigest {
    static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

enum CoreMemoryDocument {
    struct Parsed {
        var pinned: String
        var summary: String
    }

    static func parse(_ markdown: String) throws -> Parsed {
        let pinned = try innerRange(markdown, MarkdownMemoryStore.pinnedStart, MarkdownMemoryStore.pinnedEnd)
        let summary = try innerRange(markdown, MarkdownMemoryStore.summaryStart, MarkdownMemoryStore.summaryEnd)
        if pinned.overlaps(summary) { throw CoreMemoryEditError.markersBroken }
        return Parsed(
            pinned: String(markdown[pinned]).trimmingCharacters(in: .whitespacesAndNewlines),
            summary: String(markdown[summary]).trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    static func merge(original: String, pinned: String, summary: String, openedPinned: String, openedSummary: String) throws -> String {
        let pinnedRange = try innerRange(original, MarkdownMemoryStore.pinnedStart, MarkdownMemoryStore.pinnedEnd)
        let summaryRange = try innerRange(original, MarkdownMemoryStore.summaryStart, MarkdownMemoryStore.summaryEnd)
        if pinnedRange.overlaps(summaryRange) { throw CoreMemoryEditError.markersBroken }
        var edits: [(Range<String.Index>, String)] = []
        if pinned != openedPinned { edits.append((pinnedRange, pinned)) }
        if summary != openedSummary { edits.append((summaryRange, summary)) }
        var result = original
        for (range, text) in edits.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) {
            result.replaceSubrange(range, with: text)
        }
        return result
    }

    static func innerRange(_ markdown: String, _ start: String, _ end: String) throws -> Range<String.Index> {
        let starts = ranges(of: start, in: markdown)
        let ends = ranges(of: end, in: markdown)
        guard starts.count == 1, ends.count == 1, starts[0].upperBound <= ends[0].lowerBound else {
            throw CoreMemoryEditError.markersBroken
        }
        return starts[0].upperBound..<ends[0].lowerBound
    }

    private static func ranges(of needle: String, in text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        var search = text.startIndex..<text.endIndex
        while let range = text.range(of: needle, range: search) {
            found.append(range)
            search = range.upperBound..<text.endIndex
        }
        return found
    }
}
