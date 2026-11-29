import AVFoundation
import Foundation

/// 后续可换成 speech-swift、argmax-oss-swift 或其他合成器，调用方只依赖这个协议。
@MainActor
protocol SpeechSynthesizerProtocol: AnyObject {
    func speak(_ text: String) async
    func stop()
}

enum SpeechTextCleaner {
    static func clean(_ raw: String) -> String {
        var text = parkFence(raw).prose
        text = replace(text, "\\[([^\\]]+)\\]\\([^\\)]+\\)", "$1")
        text = replace(text, "`([^`\\n]+)`", "$1")
        text = replace(text, "\\*\\*([^*]+)\\*\\*", "$1")
        text = replace(text, "__([^_]+)__", "$1")
        text = replace(text, "(?m)^#{1,6}\\s*", "")
        text = replace(text, "(?m)^\\s*[-*+]\\s+", "")
        text = replace(text, "(?m)^\\s*\\d+[.)]\\s+", "")
        text = text.filter { !isEmoji($0) }
        text = replace(text, "[*_`#]+", "")
        text = replace(text, "[ \\t]{2,}", " ")
        let lines = text.components(separatedBy: "\n").map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }

    /// 完整代码块从正文里拿掉；没闭合的围栏留在 `held`，避免把代码读出来。
    static func parkFence(_ text: String) -> (prose: String, held: String) {
        var prose = ""
        var rest = text[...]
        while let start = rest.range(of: "```") {
            prose += rest[..<start.lowerBound]
            let after = rest[start.upperBound...]
            guard let end = after.range(of: "```") else {
                return (prose, String(rest[start.lowerBound...]))
            }
            rest = after[end.upperBound...]
        }
        prose += rest
        return (prose, "")
    }

    private static func replace(_ text: String, _ pattern: String, _ template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    private static func isEmoji(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            scalar.properties.isEmojiPresentation
                || (scalar.properties.isEmoji
                    && scalar.value > 0x00FF
                    && scalar.properties.generalCategory == .otherSymbol)
        }
    }
}

enum SpokenSegmenter {
    static let firstDelimiters: Set<Character> = ["，", ",", "。", "！", "？", "!", "?", ";", "；", "\n"]
    static let laterDelimiters: Set<Character> = ["。", "！", "？", "!", "?", "；", ";", "\n"]

    static func take(_ text: inout String, firstAlreadySpoken: Bool, flush: Bool) -> (segments: [String], spoke: Bool) {
        var segments: [String] = []
        var spoke = firstAlreadySpoken
        while !text.isEmpty {
            let delimiters = spoke ? laterDelimiters : firstDelimiters
            guard let index = text.firstIndex(where: { delimiters.contains($0) }) else { break }
            let end = text.index(after: index)
            let piece = String(text[..<end])
            text.removeSubrange(..<end)
            spoke = true
            let cleaned = SpeechTextCleaner.clean(piece)
            if !cleaned.isEmpty { segments.append(cleaned) }
        }
        if flush {
            let cleaned = SpeechTextCleaner.clean(text)
            text = ""
            if !cleaned.isEmpty { segments.append(cleaned) }
        }
        return (segments, spoke)
    }
}

@MainActor
final class StreamingTTSQueue {
    private let speaker: any SpeechSynthesizerProtocol
    var onAudibleChange: ((Bool) -> Void)?

    private var raw = ""
    private var spokeFirst = false
    private var pending: [String] = []
    private var worker: Task<Void, Never>?
    private var generation = 0
    private var audible = false

    init(speaker: any SpeechSynthesizerProtocol) {
        self.speaker = speaker
    }

    var isBusy: Bool { worker != nil || !pending.isEmpty }

    func consume(_ text: String) {
        guard !text.isEmpty else { return }
        raw += text
        pull(flush: false)
    }

    func finish() {
        pull(flush: true)
    }

    func interrupt() {
        generation += 1
        raw = ""
        pending.removeAll()
        spokeFirst = false
        worker?.cancel()
        worker = nil
        speaker.stop()
        setAudible(false)
    }

    func waitUntilIdle() async {
        while isBusy {
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func pull(flush: Bool) {
        let parked = SpeechTextCleaner.parkFence(raw)
        var prose = parked.prose
        let taken = SpokenSegmenter.take(&prose, firstAlreadySpoken: spokeFirst, flush: flush && parked.held.isEmpty)
        spokeFirst = taken.spoke
        raw = flush ? prose : prose + parked.held
        pending.append(contentsOf: taken.segments)
        pump()
    }

    private func pump() {
        guard worker == nil, !pending.isEmpty else { return }
        let token = generation
        worker = Task { @MainActor [weak self] in
            await self?.run(token)
        }
    }

    private func run(_ token: Int) async {
        while token == generation, !pending.isEmpty {
            let line = pending.removeFirst()
            setAudible(true)
            await speaker.speak(line)
            if token != generation { return }
        }
        guard token == generation else { return }
        worker = nil
        if pending.isEmpty {
            setAudible(false)
        } else {
            pump()
        }
    }

    private func setAudible(_ value: Bool) {
        guard audible != value else { return }
        audible = value
        onAudibleChange?(value)
    }
}

/// 每句朗读各自等待。旧句的取消回调只能结束那一句。
@MainActor
final class UtteranceSpeechWait {
    private var continuations: [UUID: CheckedContinuation<Void, Never>] = [:]

    func park(_ token: UUID, _ continuation: CheckedContinuation<Void, Never>) {
        continuations[token] = continuation
    }

    func resume(_ token: UUID) {
        continuations.removeValue(forKey: token)?.resume()
    }

    func isWaiting(_ token: UUID) -> Bool {
        continuations[token] != nil
    }
}

@MainActor
final class SystemChineseSpeaker: NSObject, SpeechSynthesizerProtocol, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private let waits = UtteranceSpeechWait()
    private var utteranceTokens: [ObjectIdentifier: UUID] = [:]
    private var activeToken: UUID?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String) async {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        let token = UUID()
        let identity = ObjectIdentifier(utterance)
        utteranceTokens[identity] = token
        activeToken = token
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waits.park(token, continuation)
            synthesizer.speak(utterance)
        }
    }

    func stop() {
        let stopping = activeToken
        synthesizer.stopSpeaking(at: .immediate)
        if let stopping { waits.resume(stopping) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let identity = ObjectIdentifier(utterance)
        MainActor.assumeIsolated { finish(identity) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let identity = ObjectIdentifier(utterance)
        MainActor.assumeIsolated { finish(identity) }
    }

    private func finish(_ identity: ObjectIdentifier) {
        guard let token = utteranceTokens.removeValue(forKey: identity) else { return }
        if activeToken == token { activeToken = nil }
        waits.resume(token)
    }
}
