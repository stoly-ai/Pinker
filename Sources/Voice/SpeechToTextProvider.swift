import AVFoundation
import CoreAudio
import CoreMedia
import Foundation
import Speech

struct SpeechAudioBuffer: Sendable, Equatable {
    var samples: [Float]
    var sampleRate: Double
}

enum SpeechPermission: Equatable, Sendable {
    case notDetermined, restricted, denied, authorized, unknown
}

enum SpeechRoute: Equatable, Sendable {
    case nativeOffline
    case legacyOnDevice
    case legacyAppleCloud
}

enum SpeechBlock: Equatable, Sendable {
    case permission
    case offlineModel
    case cloudConsent
    case unavailable

    var message: String {
        switch self {
        case .permission:
            return "没有麦克风或语音识别权限，已改用文字输入。"
        case .offlineModel:
            return "没有可用的离线中文语音，已改用文字输入。"
        case .cloudConsent:
            return "离线中文模型不可用。音频若发给苹果，单次大约 1 分钟，需要在设置里勾选允许。当前已改用文字输入。"
        case .unavailable:
            return "语音识别暂时不可用，已改用文字输入。"
        }
    }
}

enum SpeechAvailability: Equatable, Sendable {
    case ready(SpeechRoute)
    case blocked(SpeechBlock)

    var fallbackMessage: String? {
        if case .blocked(let block) = self { return block.message }
        return nil
    }
}

struct SpeechRuntimeFacts: Equatable, Sendable {
    var systemAtLeast26: Bool
    var microphone: SpeechPermission
    var speech: SpeechPermission
    var legacyOnDevice: Bool
    var nativeOfflineInstalled: Bool
    var allowAppleCloud: Bool
}

enum SpeechRoutePlanner {
    static func plan(_ facts: SpeechRuntimeFacts) -> SpeechAvailability {
        if facts.microphone != .authorized || facts.speech != .authorized {
            return .blocked(.permission)
        }
        if facts.systemAtLeast26 && facts.nativeOfflineInstalled {
            return .ready(.nativeOffline)
        }
        if facts.legacyOnDevice {
            return .ready(.legacyOnDevice)
        }
        if facts.allowAppleCloud {
            return .ready(.legacyAppleCloud)
        }
        if facts.systemAtLeast26 || !facts.legacyOnDevice {
            return .blocked(facts.allowAppleCloud ? .unavailable : .cloudConsent)
        }
        return .blocked(.offlineModel)
    }
}

/// 可插拔识别口。后续接入 speech-swift、argmax-oss-swift、sherpa-onnx 或云端 `/audio/transcriptions` 时替换实现即可。
@MainActor
protocol SpeechToTextProvider: AnyObject {
    func availability() async -> SpeechAvailability
    func transcribe(_ audio: AsyncStream<SpeechAudioBuffer>) -> AsyncThrowingStream<SpeechCaptureEvent, Error>
}

enum SpeechCaptureEvent: Equatable, Sendable {
    case partial(String)
    case final(String)
    case failed
}

/// 旧版识别只在最终结果上开口。出错或只剩临时转写时不发送。
struct LegacyRecognitionBuffer: Equatable, Sendable {
    private(set) var partial: String?
    private(set) var finalText: String?
    private(set) var failed = false

    mutating func record(text: String?, isFinal: Bool, error: Bool) {
        if let text {
            if isFinal { finalText = text } else { partial = text }
        }
        if error { failed = true }
    }

    var deliverable: String? {
        guard !failed, let finalText else { return nil }
        let trimmed = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

@MainActor
protocol SpeechPermissionPrompting: AnyObject {
    func requestAccess() async -> SpeechAvailability
}

@MainActor
protocol SpeechAudioCapturing: AnyObject {
    var isBluetoothInput: Bool { get }
    func start(onBuffer: @escaping (SpeechAudioBuffer) -> Void) async throws
    func stop()
}

enum SpeechBufferConverter {
    static func pcm(_ buffer: SpeechAudioBuffer) -> AVAudioPCMBuffer? {
        guard buffer.sampleRate > 0, !buffer.samples.isEmpty,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.sampleRate,
                                         channels: 1, interleaved: false),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(buffer.samples.count)),
              let channel = pcm.floatChannelData else { return nil }
        pcm.frameLength = AVAudioFrameCount(buffer.samples.count)
        channel[0].assign(from: buffer.samples, count: buffer.samples.count)
        return pcm
    }
}

enum BluetoothInputProbe {
    static func isBluetooth() -> Bool {
        var device = AudioDeviceID()
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return false }
        var transport: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        address.mSelector = kAudioDevicePropertyTransportType
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr else { return false }
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }
}

@MainActor
final class MicrophoneCapture: SpeechAudioCapturing {
    var bluetoothProbe: () -> Bool = BluetoothInputProbe.isBluetooth
    var isBluetoothInput: Bool { bluetoothProbe() }
    private let engine = AVAudioEngine()
    private var started = false

    func start(onBuffer: @escaping (SpeechAudioBuffer) -> Void) async throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw SpeechCaptureFailure.microphoneUnavailable
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            guard let channel = buffer.floatChannelData else { return }
            let frames = Int(buffer.frameLength)
            let samples = Array(UnsafeBufferPointer(start: channel[0], count: frames))
            onBuffer(SpeechAudioBuffer(samples: samples, sampleRate: format.sampleRate))
        }
        engine.prepare()
        try engine.start()
        started = true
    }

    func stop() {
        guard started else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        started = false
    }
}

enum SpeechCaptureFailure: LocalizedError {
    case microphoneUnavailable
    case recognitionFailed

    var errorDescription: String? {
        switch self {
        case .microphoneUnavailable: "麦克风暂时打不开，已改用文字输入。"
        case .recognitionFailed: "没有听清，已改用文字输入。"
        }
    }
}

@MainActor
final class AppleSpeechToTextProvider: SpeechToTextProvider, SpeechPermissionPrompting {
    var allowAppleCloud: () -> Bool = { false }
    private let locale = Locale(identifier: "zh-CN")

    func availability() async -> SpeechAvailability {
        SpeechRoutePlanner.plan(await runtimeFacts())
    }

    func requestAccess() async -> SpeechAvailability {
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { _ in continuation.resume() }
        }
        return SpeechRoutePlanner.plan(await runtimeFacts())
    }

    func transcribe(_ audio: AsyncStream<SpeechAudioBuffer>) -> AsyncThrowingStream<SpeechCaptureEvent, Error> {
        let allowCloud = allowAppleCloud()
        return AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                do {
                    let facts = await self.runtimeFacts()
                    switch SpeechRoutePlanner.plan(facts) {
                    case .ready(.nativeOffline):
                        if #available(macOS 26, *) {
                            try await self.transcribeNative(audio, continuation: continuation)
                        } else {
                            try await self.transcribeLegacy(
                                audio, onDevice: true, allowCloud: false, continuation: continuation
                            )
                        }
                    case .ready(let route):
                        try await self.transcribeLegacy(audio, onDevice: route == .legacyOnDevice, allowCloud: allowCloud,
                                                        continuation: continuation)
                    case .blocked:
                        continuation.finish(throwing: SpeechCaptureFailure.recognitionFailed)
                    }
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: SpeechCaptureFailure.recognitionFailed)
                }
            }
            continuation.onTermination = { reason in
                if case .cancelled = reason { task.cancel() }
            }
        }
    }

    func runtimeFacts() async -> SpeechRuntimeFacts {
        let microphone = Self.permission(AVCaptureDevice.authorizationStatus(for: .audio))
        let speech = Self.permission(SFSpeechRecognizer.authorizationStatus())
        let recognizer = SFSpeechRecognizer(locale: locale)
        var nativeInstalled = false
        if #available(macOS 26, *) {
            nativeInstalled = await Self.nativeOfflineInstalled(locale)
        }
        return SpeechRuntimeFacts(
            systemAtLeast26: ProcessInfo.processInfo.isOperatingSystemAtLeast(
                OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)
            ),
            microphone: microphone,
            speech: speech,
            legacyOnDevice: recognizer?.supportsOnDeviceRecognition == true,
            nativeOfflineInstalled: nativeInstalled,
            allowAppleCloud: allowAppleCloud()
        )
    }

    @available(macOS 26, *)
    private static func nativeOfflineInstalled(_ locale: Locale) async -> Bool {
        guard SpeechTranscriber.isAvailable,
              let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return false }
        let transcriber = SpeechTranscriber(locale: supported, preset: .progressiveTranscription)
        return await AssetInventory.status(forModules: [transcriber]) == .installed
    }

    @available(macOS 26, *)
    private func transcribeNative(
        _ audio: AsyncStream<SpeechAudioBuffer>,
        continuation: AsyncThrowingStream<SpeechCaptureEvent, Error>.Continuation
    ) async throws {
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw SpeechCaptureFailure.recognitionFailed
        }
        let transcriber = SpeechTranscriber(locale: supported, preset: .progressiveTranscription)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let results = Task {
            var finalText = ""
            for try await result in transcriber.results {
                let text = String(result.text.characters)
                if result.isFinal {
                    finalText += text
                    continuation.yield(.final(finalText))
                } else if !text.isEmpty {
                    continuation.yield(.partial(text))
                }
            }
        }
        var last: CMTime?
        for await buffer in audio {
            try Task.checkCancellation()
            guard let pcm = SpeechBufferConverter.pcm(buffer) else { continue }
            let input = AnalyzerInput(buffer: pcm)
            let sequence = AsyncStream<AnalyzerInput> { stream in
                stream.yield(input)
                stream.finish()
            }
            last = try await analyzer.analyzeSequence(sequence)
        }
        if let last {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        try await results.value
        continuation.finish()
    }

    private func transcribeLegacy(
        _ audio: AsyncStream<SpeechAudioBuffer>,
        onDevice: Bool,
        allowCloud: Bool,
        continuation: AsyncThrowingStream<SpeechCaptureEvent, Error>.Continuation
    ) async throws {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw SpeechCaptureFailure.recognitionFailed
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = onDevice || !allowCloud
        let (updates, updateContinuation) = AsyncStream.makeStream(of: SpeechCaptureEvent?.self)
        let task = recognizer.recognitionTask(with: request) { result, error in
            if let result {
                let text = result.bestTranscription.formattedString
                updateContinuation.yield(result.isFinal ? .final(text) : .partial(text))
                if result.isFinal { updateContinuation.finish() }
            }
            if error != nil {
                updateContinuation.yield(.failed)
                updateContinuation.finish()
            }
        }
        var samples = 0
        var rate = 16_000.0
        for await buffer in audio {
            try Task.checkCancellation()
            rate = buffer.sampleRate
            samples += buffer.samples.count
            if !onDevice, Double(samples) / rate >= 60 {
                break
            }
            if let pcm = SpeechBufferConverter.pcm(buffer) {
                request.append(pcm)
            }
        }
        request.endAudio()
        var buffer = LegacyRecognitionBuffer()
        for await event in updates {
            guard let event else { continue }
            switch event {
            case .partial(let text):
                buffer.record(text: text, isFinal: false, error: false)
                continuation.yield(event)
            case .final(let text):
                buffer.record(text: text, isFinal: true, error: false)
                continuation.yield(event)
            case .failed:
                buffer.record(text: nil, isFinal: false, error: true)
            }
        }
        task.cancel()
        if buffer.failed {
            throw SpeechCaptureFailure.recognitionFailed
        }
        continuation.finish()
    }

    private static func permission(_ status: AVAuthorizationStatus) -> SpeechPermission {
        switch status {
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        case .authorized: .authorized
        @unknown default: .unknown
        }
    }

    private static func permission(_ status: SFSpeechRecognizerAuthorizationStatus) -> SpeechPermission {
        switch status {
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        case .authorized: .authorized
        @unknown default: .unknown
        }
    }
}
