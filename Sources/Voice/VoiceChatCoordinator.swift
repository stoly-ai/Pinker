import AppKit
import Foundation

@MainActor
protocol VoiceClock: AnyObject {
    func sleep(_ duration: Duration) async throws
}

@MainActor
final class SystemVoiceClock: VoiceClock {
    func sleep(_ duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

@MainActor
protocol MicCuePlaying: AnyObject {
    func play()
}

@MainActor
final class ToneMicCue: MicCuePlaying {
    func play() {
        NSSound(data: MicCueTone.wavData())?.play()
    }
}

enum MicCueTone {
    static func wavData(frequency: Double = 880, seconds: Double = 0.08, sampleRate: Double = 22_050) -> Data {
        let frames = Int(sampleRate * seconds)
        var data = Data(capacity: 44 + frames * 2)
        func append(_ string: String) { data.append(contentsOf: string.utf8) }
        func append32(_ value: UInt32) { var little = value.littleEndian; withUnsafeBytes(of: &little) { data.append(contentsOf: $0) } }
        func append16(_ value: UInt16) { var little = value.littleEndian; withUnsafeBytes(of: &little) { data.append(contentsOf: $0) } }
        append("RIFF")
        append32(UInt32(36 + frames * 2))
        append("WAVE")
        append("fmt ")
        append32(16)
        append16(1)
        append16(1)
        append32(UInt32(sampleRate))
        append32(UInt32(sampleRate * 2))
        append16(2)
        append16(16)
        append("data")
        append32(UInt32(frames * 2))
        for frame in 0..<frames {
            let envelope = min(1, Double(frame) / 80) * min(1, Double(frames - frame) / 80)
            let sample = sin(2 * Double.pi * frequency * Double(frame) / sampleRate) * envelope
            append16(UInt16(bitPattern: Int16(max(-1, min(1, sample)) * 32_000)))
        }
        return data
    }
}

/// 按住说话：先停掉正在播的话，再响提示音，并把按下后的声音留在缓冲里，避免吞掉第一个字。
@MainActor
final class VoiceChatCoordinator {
    var preRoll: Duration = .milliseconds(400)
    var onTranscript: (String) -> Void = { _ in }
    var onFallback: (String) -> Void = { _ in }
    var onBargeIn: () -> Void = {}
    var send: (PetStateEvent) -> Void = { _ in }
    private(set) var bluetoothHFPNotice = false

    private let provider: any SpeechToTextProvider
    private let capture: any SpeechAudioCapturing
    private let clock: any VoiceClock
    private let cue: any MicCuePlaying
    private let tts: StreamingTTSQueue
    private let inbox = AudioInbox()
    private var recognition: Task<Void, Never>?
    private var listenID: UUID?
    private var talking = false

    init(provider: any SpeechToTextProvider, capture: any SpeechAudioCapturing, clock: any VoiceClock,
         cue: any MicCuePlaying, tts: StreamingTTSQueue) {
        self.provider = provider
        self.capture = capture
        self.clock = clock
        self.cue = cue
        self.tts = tts
    }

    var bluetoothNotice: String? {
        bluetoothHFPNotice ? "蓝牙耳机开麦时，系统可能会短暂切到通话音质。" : nil
    }

    func beginTalking() async {
        guard !talking else { return }
        talking = true
        onBargeIn()
        tts.interrupt()
        cue.play()
        var availability = await provider.availability()
        if case .blocked(.permission) = availability, let prompting = provider as? any SpeechPermissionPrompting {
            availability = await prompting.requestAccess()
        }
        guard case .ready = availability else {
            talking = false
            onFallback(availability.fallbackMessage ?? SpeechBlock.unavailable.message)
            return
        }
        bluetoothHFPNotice = capture.isBluetoothInput
        let id = UUID()
        listenID = id
        send(.aiPhaseChanged(interactionID: id, phase: .listening))
        inbox.reset()
        do {
            try capture.start { [inbox] buffer in inbox.accept(buffer) }
        } catch {
            finishListening(restore: true)
            talking = false
            onFallback((error as? LocalizedError)?.errorDescription ?? SpeechBlock.unavailable.message)
            return
        }
        try? await clock.sleep(preRoll)
        guard talking else { return }
        let (stream, continuation) = AsyncStream<SpeechAudioBuffer>.makeStream()
        let buffered = inbox.beginLive(continuation)
        for sample in buffered { continuation.yield(sample) }
        let events = provider.transcribe(stream)
        recognition = Task { @MainActor in
            var transcript = ""
            do {
                for try await event in events {
                    switch event {
                    case .partial(let text): transcript = text
                    case .final(let text): transcript = text
                    }
                }
            } catch {
                self.onFallback(SpeechBlock.unavailable.message)
                self.finishListening(restore: true)
                return
            }
            let cleaned = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty {
                self.finishListening(restore: true)
                self.onFallback("没有听清，已改用文字输入。")
            } else {
                self.finishListening(restore: false)
                self.onTranscript(cleaned)
            }
        }
    }

    func endTalking() async {
        guard talking else { return }
        talking = false
        capture.stop()
        inbox.finish()
        await recognition?.value
        recognition = nil
    }

    private func finishListening(restore: Bool) {
        if restore, let listenID {
            send(.aiInteractionEnded(interactionID: listenID))
        }
        self.listenID = nil
    }
}

private final class AudioInbox: @unchecked Sendable {
    private let gate = NSLock()
    private var early: [SpeechAudioBuffer] = []
    private var live: AsyncStream<SpeechAudioBuffer>.Continuation?

    func reset() {
        gate.lock()
        early.removeAll()
        live = nil
        gate.unlock()
    }

    func accept(_ buffer: SpeechAudioBuffer) {
        gate.lock()
        defer { gate.unlock() }
        if let live {
            live.yield(buffer)
        } else {
            early.append(buffer)
        }
    }

    func beginLive(_ continuation: AsyncStream<SpeechAudioBuffer>.Continuation) -> [SpeechAudioBuffer] {
        gate.lock()
        defer { gate.unlock() }
        let buffered = early
        early.removeAll()
        live = continuation
        return buffered
    }

    func finish() {
        gate.lock()
        live?.finish()
        live = nil
        gate.unlock()
    }
}
