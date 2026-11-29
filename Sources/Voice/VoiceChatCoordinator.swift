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
    var onTranscript: (String, Int) -> Void = { _, _ in }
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
    private var rounds: [Int: TalkRound] = [:]
    private var captureOwner: Int?
    private var pressSerial = 0
    private var heldSerial: Int?
    private var discardThroughSerial = 0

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
        guard heldSerial == nil else { return }
        pressSerial += 1
        let serial = pressSerial
        rounds[serial] = TalkRound()
        heldSerial = serial
        onBargeIn()
        tts.interrupt()
        cue.play()
        var availability = await provider.availability()
        guard heldSerial == serial else {
            rounds[serial] = nil
            return
        }
        if case .blocked(.permission) = availability, let prompting = provider as? any SpeechPermissionPrompting {
            availability = await prompting.requestAccess()
            guard heldSerial == serial else {
                rounds[serial] = nil
                return
            }
        }
        guard case .ready = availability else {
            if heldSerial == serial { heldSerial = nil }
            rounds[serial] = nil
            onFallback(availability.fallbackMessage ?? SpeechBlock.unavailable.message)
            return
        }
        bluetoothHFPNotice = capture.isBluetoothInput
        inbox.reset()
        do {
            try await capture.start { [inbox] buffer in inbox.accept(buffer) }
        } catch {
            if heldSerial == serial { heldSerial = nil }
            rounds[serial] = nil
            onFallback((error as? LocalizedError)?.errorDescription ?? SpeechBlock.unavailable.message)
            return
        }
        guard heldSerial == serial else {
            if captureOwner == nil {
                capture.stop()
                inbox.finish()
            }
            rounds[serial] = nil
            return
        }
        captureOwner = serial
        let id = UUID()
        rounds[serial]?.listenID = id
        send(.aiPhaseChanged(interactionID: id, phase: .listening))
        try? await clock.sleep(preRoll)
        guard heldSerial == serial, rounds[serial]?.discard != true else {
            releaseCapture(ownedBy: serial)
            finishListening(serial)
            return
        }
        let (stream, continuation) = AsyncStream<SpeechAudioBuffer>.makeStream()
        let buffered = inbox.beginLive(continuation)
        for sample in buffered { continuation.yield(sample) }
        let events = provider.transcribe(stream)
        let recognition = Task { @MainActor in
            var buffer = LegacyRecognitionBuffer()
            do {
                for try await event in events {
                    switch event {
                    case .partial(let text):
                        buffer.record(text: text, isFinal: false, error: false)
                    case .final(let text):
                        buffer.record(text: text, isFinal: true, error: false)
                    case .failed:
                        buffer.record(text: nil, isFinal: false, error: true)
                    }
                }
            } catch {
                buffer.record(text: nil, isFinal: false, error: true)
            }
            let discarded = serial <= self.discardThroughSerial || self.rounds[serial]?.discard == true
            self.finishListening(serial)
            guard !discarded, self.canSubmit(serial) else { return }
            if let cleaned = buffer.deliverable {
                self.onTranscript(cleaned, serial)
            } else {
                self.onFallback(buffer.failed
                    ? (SpeechCaptureFailure.recognitionFailed.errorDescription ?? "没有听清，已改用文字输入。")
                    : "没有听清，已改用文字输入。")
            }
        }
        rounds[serial]?.recognition = recognition
    }

    /// 松键并发送：停掉这一轮采集，等最终转写后再交给聊天。
    func endTalking() async {
        await closeHeld(discard: false)
    }

    /// 取消并丢弃：无论手指是否还按着，所有还没送出的轮次都不再发送。
    func cancelTalking() async {
        discardPendingTalk()
    }

    /// 进入彻底隐身时同步调用：已松键、仍在等转写的轮次也一并丢弃。
    func discardPendingTalk() {
        discardThroughSerial = max(discardThroughSerial, pressSerial)
        heldSerial = nil
        let pending = rounds.keys.filter { $0 <= discardThroughSerial }
        for serial in pending {
            rounds[serial]?.discard = true
            releaseCapture(ownedBy: serial)
            finishListening(serial)
            rounds[serial]?.recognition?.cancel()
        }
    }

    func canSubmit(_ serial: Int) -> Bool {
        serial > discardThroughSerial
    }

    private func closeHeld(discard: Bool) async {
        guard let serial = heldSerial else { return }
        heldSerial = nil
        rounds[serial]?.discard = discard
        releaseCapture(ownedBy: serial)
        if let recognition = rounds[serial]?.recognition {
            await recognition.value
        } else {
            finishListening(serial)
        }
        rounds[serial] = nil
    }

    private func releaseCapture(ownedBy serial: Int) {
        guard captureOwner == serial else { return }
        capture.stop()
        inbox.finish()
        captureOwner = nil
    }

    private func finishListening(_ serial: Int) {
        guard let listenID = rounds[serial]?.listenID else { return }
        rounds[serial]?.listenID = nil
        send(.aiInteractionEnded(interactionID: listenID))
    }
}

private struct TalkRound {
    var recognition: Task<Void, Never>?
    var listenID: UUID?
    var discard = false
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
