import AVFoundation
import Foundation
import Speech

@MainActor
enum OfflineSpeechProbe {
    struct Result {
        let native: String
        let legacy: String
        let microphone: String
    }

    private struct Measurement {
        let text: String
        let firstText: Duration?
        let total: Duration

        @MainActor var summary: String {
            let expected = OfflineSpeechProbe.normalized(OfflineSpeechProbe.fixtureText)
            let actual = OfflineSpeechProbe.normalized(text)
            let distance = OfflineSpeechProbe.editDistance(expected, actual)
            let accuracy = max(0, 1 - Double(distance) / Double(expected.count))
            let first = firstText.map { "\(Int($0 * 1000 / .seconds(1))) ms" } ?? "无"
            let elapsed = Int(total * 1000 / .seconds(1))
            return "「\(text)」 · 字符准确率 \(Int((accuracy * 100).rounded()))%（\(distance)/\(expected.count) 字符编辑） · 首字 \(first) · 完成 \(elapsed) ms"
        }
    }

    private enum ProbeError: LocalizedError {
        case synthesis(Int32)
        case timeout
        case noFinalResult

        var errorDescription: String? {
            switch self {
            case .synthesis(let status): "本地普通话测试音生成失败（退出状态 \(status)）"
            case .timeout: "转写超过 15 秒"
            case .noFinalResult: "转写没有最终结果"
            }
        }
    }

    private static let locale = Locale(identifier: "zh-CN")
    private static let fixtureText = "你好，今天的天气很好。"

    static func run() async -> Result {
        let microphone = microphonePermission(AVCaptureDevice.authorizationStatus(for: .audio))
        let speechAuthorization = SFSpeechRecognizer.authorizationStatus()
        let recognizer = SFSpeechRecognizer(locale: locale)

        var legacy = "语音权限 \(speechPermission(speechAuthorization))"
        if let recognizer {
            legacy += " · 服务可用 \(recognizer.isAvailable) · 支持离线 \(recognizer.supportsOnDeviceRecognition)"
        } else {
            legacy += " · 无 zh-CN 识别器"
        }

        var native = "需要 macOS 26+"
        var nativeLocale: Locale?
        if #available(macOS 26, *) {
            let available = SpeechTranscriber.isAvailable
            native = "硬件可用 \(available)"
            if available, let supportedLocale = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
                let transcriber = SpeechTranscriber(locale: supportedLocale, preset: .progressiveTranscription)
                let assets = await AssetInventory.status(forModules: [transcriber])
                native += " · \(supportedLocale.identifier) 模型 \(assets)"
                if assets == .installed { nativeLocale = supportedLocale }
            } else {
                native += " · zh-CN 不可用"
            }
        }

        let runLegacy = speechAuthorization == .authorized
            && recognizer?.isAvailable == true && recognizer?.supportsOnDeviceRecognition == true
        guard nativeLocale != nil || runLegacy else {
            return Result(native: native, legacy: legacy, microphone: microphone)
        }

        let file: URL
        do {
            file = try await makeFixture(text: fixtureText)
        } catch {
            if nativeLocale != nil { native += " · " + failure(error) }
            if runLegacy { legacy += " · " + failure(error) }
            return Result(native: native, legacy: legacy, microphone: microphone)
        }
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        if #available(macOS 26, *), let nativeLocale {
            do {
                native += " · " + (try await transcribeNative(file, locale: nativeLocale)).summary
            } catch {
                native += " · " + failure(error)
            }
        }
        if runLegacy, let recognizer {
            do {
                legacy += " · " + (try await transcribeLegacy(file, with: recognizer)).summary
            } catch {
                legacy += " · " + failure(error)
            }
        }

        return Result(native: native, legacy: legacy, microphone: microphone)
    }

    static func microphonePermission(_ status: AVAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: "未决定"
        case .restricted: "受限"
        case .denied: "拒绝"
        case .authorized: "已授权"
        @unknown default: "未知（\(status.rawValue)）"
        }
    }

    static func speechPermission(_ status: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: "未决定"
        case .restricted: "受限"
        case .denied: "拒绝"
        case .authorized: "已授权"
        @unknown default: "未知（\(status.rawValue)）"
        }
    }

    private nonisolated static func makeFixture(text: String) async throws -> URL {
        return try await Task.detached {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("PixelPet-M0-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
            let file = directory.appendingPathComponent("mandarin.aiff")
            do {
                let say = Process()
                say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
                say.arguments = ["-v", "Tingting", "-o", file.path, text]
                say.standardOutput = FileHandle.nullDevice
                say.standardError = FileHandle.nullDevice
                try say.run()
                say.waitUntilExit()
                guard say.terminationStatus == 0 else { throw ProbeError.synthesis(say.terminationStatus) }
                return file
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
        }.value
    }

    @available(macOS 26, *)
    private static func transcribeNative(_ url: URL, locale: Locale) async throws -> Measurement {
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let file = try AVAudioFile(forReading: url)
        let started = ContinuousClock.now
        let timeout = Task {
            try await Task.sleep(for: .seconds(15))
            await analyzer.cancelAndFinishNow()
        }
        defer { timeout.cancel() }

        async let measurement = collectNativeResults(from: transcriber, started: started)
        do {
            if let lastSample = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: lastSample)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return try await measurement
        } catch {
            await analyzer.cancelAndFinishNow()
            if started.duration(to: .now) >= .seconds(15) { throw ProbeError.timeout }
            throw error
        }
    }

    @available(macOS 26, *)
    private static func collectNativeResults(
        from transcriber: SpeechTranscriber, started: ContinuousClock.Instant
    ) async throws -> Measurement {
        var first: Duration?
        var finalText = ""
        for try await result in transcriber.results {
            let text = String(result.text.characters)
            if first == nil, !normalized(text).isEmpty { first = started.duration(to: .now) }
            if result.isFinal { finalText += text }
        }
        guard !normalized(finalText).isEmpty else { throw ProbeError.noFinalResult }
        return Measurement(text: finalText, firstText: first, total: started.duration(to: .now))
    }

    private enum LegacyUpdate: Sendable {
        case result(String, final: Bool, time: Duration)
        case error(String, Int)
        case timeout
    }

    private static func transcribeLegacy(_ url: URL, with recognizer: SFSpeechRecognizer) async throws -> Measurement {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true

        let (updates, continuation) = AsyncStream.makeStream(of: LegacyUpdate.self)
        let started = ContinuousClock.now
        let task = recognizer.recognitionTask(with: request) { result, error in
            if let result {
                continuation.yield(.result(
                    result.bestTranscription.formattedString, final: result.isFinal, time: started.duration(to: .now)
                ))
            }
            if let error = error as NSError? {
                continuation.yield(.error(error.domain, error.code))
            }
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(15))
            continuation.yield(.timeout)
        }
        defer {
            timeout.cancel()
            task.cancel()
            continuation.finish()
        }

        var first: Duration?
        for await update in updates {
            switch update {
            case .result(let text, let final, let time):
                if first == nil, !normalized(text).isEmpty { first = time }
                if final, !normalized(text).isEmpty {
                    return Measurement(text: text, firstText: first, total: time)
                }
            case .error(let domain, let code):
                throw NSError(domain: domain, code: code)
            case .timeout:
                throw ProbeError.timeout
            }
        }
        throw ProbeError.noFinalResult
    }

    private static func failure(_ error: Error) -> String {
        if let error = error as? ProbeError { return error.localizedDescription }
        let systemError = error as NSError
        return "转写失败（\(systemError.domain) \(systemError.code)）"
    }

    private static func normalized(_ text: String) -> [Character] {
        text.filter { !$0.isWhitespace && !$0.isPunctuation }
    }

    private static func editDistance(_ expected: [Character], _ actual: [Character]) -> Int {
        var previous = Array(0...actual.count)
        for (index, expectedCharacter) in expected.enumerated() {
            var current = [index + 1]
            for (column, actualCharacter) in actual.enumerated() {
                let substitution = previous[column] + (expectedCharacter == actualCharacter ? 0 : 1)
                current.append(min(previous[column + 1] + 1, current[column] + 1, substitution))
            }
            previous = current
        }
        return previous[actual.count]
    }
}
