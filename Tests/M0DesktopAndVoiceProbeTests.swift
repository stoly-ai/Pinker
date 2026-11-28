import AppKit
import Carbon
import Darwin
import XCTest
@testable import PixelPet

final class M0DesktopAndVoiceProbeTests: XCTestCase {
    @MainActor
    func testPanelPoliciesAndSharingSwitch() {
        let overlay = PetOverlayPanel()
        let hud = BubbleHUDPanel { _ in XCTFail("Creating a panel must not submit text") }

        for panel in [overlay as NSPanel, hud as NSPanel] {
            XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
            XCTAssertFalse(panel.styleMask.contains(.titled))
            XCTAssertTrue(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
            XCTAssertEqual(panel.level, .floating)
            XCTAssertFalse(panel.hidesOnDeactivate)
            XCTAssertFalse(panel.canBecomeMain)
        }

        XCTAssertFalse(overlay.canBecomeKey)
        XCTAssertTrue(hud.canBecomeKey)
        XCTAssertEqual(overlay.frame.size, NSSize(width: 128, height: 128))
        XCTAssertEqual(overlay.sharingType, .readOnly)
        let excluded = overlay.applyingCaptureExclusion(true)
        XCTAssertEqual(excluded.sharingType, .none)
        let restored = excluded.applyingCaptureExclusion(false)
        XCTAssertEqual(restored.sharingType, .readOnly)
        XCTAssertEqual(restored.frame, overlay.frame)
    }

    @MainActor
    func testHUDSubmitEscapeAndFirstMouse() throws {
        var submitted: [String] = []
        let hud = BubbleHUDPanel { submitted.append($0) }
        let input = try XCTUnwrap(hud.contentView?.subviews.compactMap { $0 as? NSTextView }.first)
        XCTAssertTrue(input.acceptsFirstMouse(for: nil))

        input.string = " 你好 "
        XCTAssertTrue(hud.textView(input, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(submitted, ["你好"])
        XCTAssertEqual(input.string, "")

        input.string = "取消"
        XCTAssertTrue(hud.textView(input, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(submitted, ["你好"])
        XCTAssertEqual(input.string, "")
    }

    @MainActor
    func testCarbonRegistersRejectsDuplicatesAndCanRegisterAgain() throws {
        let manager = HotkeyManager()
        defer { manager.unregister() }
        try manager.register()
        XCTAssertTrue(manager.isRegistered)
        for shortcut in HotkeyManager.Shortcut.allCases {
            XCTAssertEqual(try manager.checkDuplicateRegistration(shortcut), OSStatus(eventHotKeyExistsErr))
        }

        manager.unregister()
        XCTAssertFalse(manager.isRegistered)
        try manager.register()
        XCTAssertTrue(manager.isRegistered)
    }

    @MainActor
    func testCarbonRollsBackAfterSecondShortcutConflicts() throws {
        let target = GetApplicationEventTarget()
        var blocker: EventHotKeyRef?
        let modifiers = UInt32(controlKey | optionKey)
        let options = UInt32(kEventHotKeyExclusive)
        XCTAssertEqual(
            RegisterEventHotKey(UInt32(kVK_ANSI_K), modifiers, EventHotKeyID(signature: 0x4D305453, id: 1),
                                target, options, &blocker), noErr
        )
        let registeredBlocker = try XCTUnwrap(blocker)
        defer { UnregisterEventHotKey(registeredBlocker) }

        let manager = HotkeyManager()
        XCTAssertThrowsError(try manager.register()) { error in
            guard case HotkeyManager.RegistrationError.shortcut(.textInput, let status) = error else {
                return XCTFail("Expected a Ctrl–Option–K conflict, got \(error)")
            }
            XCTAssertEqual(status, OSStatus(eventHotKeyExistsErr))
        }
        XCTAssertFalse(manager.isRegistered)

        var space: EventHotKeyRef?
        XCTAssertEqual(
            RegisterEventHotKey(UInt32(kVK_Space), modifiers, EventHotKeyID(signature: 0x4D305453, id: 2),
                                target, options, &space), noErr
        )
        if let space { XCTAssertEqual(UnregisterEventHotKey(space), noErr) }
    }

    @MainActor
    func testCarbonEventDispatchConsumesRepeatsAndIgnoresForeignSignature() throws {
        let manager = HotkeyManager()
        defer { manager.unregister() }
        try manager.register()

        var edges: [String] = []
        manager.onEdge = { edges.append("\($0.rawValue)-\($1)") }
        func send(_ kind: Int, id: HotkeyManager.Shortcut, signature: OSType = HotkeyManager.signature) throws -> OSStatus {
            var event: EventRef?
            XCTAssertEqual(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kind), 0, 0, &event), noErr)
            let created = try XCTUnwrap(event)
            defer { ReleaseEvent(created) }
            var hotkeyID = EventHotKeyID(signature: signature, id: id.rawValue)
            XCTAssertEqual(
                SetEventParameter(
                    created, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    MemoryLayout<EventHotKeyID>.size, &hotkeyID
                ), noErr
            )
            return SendEventToEventTarget(created, GetApplicationEventTarget())
        }

        XCTAssertEqual(try send(kEventHotKeyPressed, id: .pushToTalk, signature: 0xFFFFFFFF), OSStatus(eventNotHandledErr))
        XCTAssertEqual(try send(kEventHotKeyReleased, id: .pushToTalk), noErr)
        XCTAssertEqual(try send(kEventHotKeyPressed, id: .pushToTalk), noErr)
        XCTAssertEqual(try send(kEventHotKeyPressed, id: .pushToTalk), noErr)
        XCTAssertEqual(try send(kEventHotKeyPressed, id: .textInput), noErr)
        XCTAssertEqual(try send(kEventHotKeyReleased, id: .pushToTalk), noErr)
        XCTAssertEqual(try send(kEventHotKeyReleased, id: .textInput), noErr)
        XCTAssertEqual(try send(kEventHotKeyPressed, id: .pushToTalk), noErr)
        XCTAssertEqual(try send(kEventHotKeyReleased, id: .pushToTalk), noErr)
        XCTAssertEqual(edges, ["1-pressed", "2-pressed", "1-released", "2-released", "1-pressed", "1-released"])
    }

    @MainActor
    func testSynthesisTimeoutKillsUnresponsiveChildCleansUpAndCanRetry() async throws {
        let root = try speechTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let child = Process()
        do {
            try await OfflineSpeechProbe.withFixture(
                text: "fixture", temporaryRoot: root, timeout: .milliseconds(400),
                makeProcess: { file, _ in
                    configureSpeechChild(
                        child, script: #"trap '' TERM; printf partial > "$1"; exec /bin/sleep 60"#, file: file
                    )
                }
            ) { _ in
                XCTFail("A timed-out fixture must not reach recognition")
            }
            XCTFail("Expected a synthesis timeout")
        } catch {
            XCTAssertEqual(error as? OfflineSpeechProbe.ProbeError, .synthesisTimeout)
        }

        XCTAssertFalse(child.isRunning)
        XCTAssertEqual(child.terminationReason, .uncaughtSignal)
        XCTAssertEqual(child.terminationStatus, SIGKILL)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])

        let text = try await OfflineSpeechProbe.withFixture(
            text: "fixture", temporaryRoot: root,
            makeProcess: { file, _ in
                configureSpeechChild(Process(), script: #"printf retry > "$1""#, file: file)
            },
            use: { try String(contentsOf: $0, encoding: .utf8) }
        )
        XCTAssertEqual(text, "retry")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    @MainActor
    func testSynthesisCancellationStopsChildAndCleansUp() async throws {
        let root = try speechTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let child = Process()
        let (started, start) = AsyncStream<Void>.makeStream()
        let check = Task {
            try await OfflineSpeechProbe.withFixture(
                text: "fixture", temporaryRoot: root, timeout: .seconds(5),
                makeProcess: { file, _ in
                    start.yield()
                    return configureSpeechChild(child, script: #"printf partial > "$1"; exec /bin/sleep 60"#, file: file)
                }
            ) { _ in
                XCTFail("A cancelled fixture must not reach recognition")
            }
        }
        var launches = started.makeAsyncIterator()
        _ = await launches.next()
        start.finish()
        check.cancel()
        do {
            try await check.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertFalse(child.isRunning)
        XCTAssertEqual(child.terminationReason, .uncaughtSignal)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    @MainActor
    func testSynthesisFailureCleansUpPartialFixture() async throws {
        let root = try speechTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            try await OfflineSpeechProbe.withFixture(
                text: "fixture", temporaryRoot: root,
                makeProcess: { file, _ in
                    configureSpeechChild(Process(), script: #"printf partial > "$1"; exit 23"#, file: file)
                }
            ) { _ in
                XCTFail("A failed fixture must not reach recognition")
            }
            XCTFail("Expected synthesis failure")
        } catch {
            XCTAssertEqual(error as? OfflineSpeechProbe.ProbeError, .synthesis(23))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    @MainActor
    func testNativeTimeoutRejectsAlreadyCollectedFinalFragment() async throws {
        let session = NativeSpeechTestSession()
        do {
            let result = try await OfflineSpeechProbe.finishNativeTranscription(
                timeout: .milliseconds(250), analyze: session.waitForAbort,
                collect: session.collectPartialResult, cancel: session.abort
            )
            XCTFail("A partial final fragment must not produce metrics: \(result.summary)")
        } catch {
            XCTAssertEqual(error as? OfflineSpeechProbe.ProbeError, .timeout)
        }
        XCTAssertTrue(session.collectedPartialResult)
        XCTAssertEqual(session.abortCount, 1)
    }

    @MainActor
    func testNativeCompletionRequiresAnalysisAndReturnsMetrics() async throws {
        let measurement = try await OfflineSpeechProbe.finishNativeTranscription(
            analyze: {},
            collect: {
                OfflineSpeechProbe.Measurement(text: "你好，今天的天气很好。", firstText: .milliseconds(12), total: .milliseconds(20))
            },
            cancel: { XCTFail("A completed session must not be aborted") }
        )
        XCTAssertTrue(measurement.summary.contains("100%"))
        XCTAssertEqual(measurement.firstText, .milliseconds(12))
        XCTAssertEqual(measurement.total, .milliseconds(20))
    }

    @MainActor
    func testNativeCancellationRejectsFinalFragmentAndAbortsAnalyzer() async throws {
        let session = NativeSpeechTestSession()
        let (collected, markCollected) = AsyncStream<Void>.makeStream()
        let check = Task {
            try await OfflineSpeechProbe.finishNativeTranscription(
                analyze: session.waitForAbort,
                collect: {
                    let measurement = session.collectPartialResult()
                    markCollected.yield()
                    return measurement
                },
                cancel: session.abort
            )
        }
        var fragments = collected.makeAsyncIterator()
        _ = await fragments.next()
        markCollected.finish()
        check.cancel()
        do {
            _ = try await check.value
            XCTFail("Cancelled analysis must not produce metrics")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertTrue(session.collectedPartialResult)
        XCTAssertEqual(session.abortCount, 1)
    }

    @MainActor
    func testNativeAnalysisFailurePreservesErrorAndAbortsAnalyzer() async throws {
        let session = NativeSpeechTestSession()
        do {
            _ = try await OfflineSpeechProbe.finishNativeTranscription(
                analyze: { throw OfflineSpeechProbe.ProbeError.noFinalResult },
                collect: session.collectPartialResult, cancel: session.abort
            )
            XCTFail("Failed analysis must not produce metrics")
        } catch {
            XCTAssertEqual(error as? OfflineSpeechProbe.ProbeError, .noFinalResult)
        }
        XCTAssertEqual(session.abortCount, 1)
    }

    private func speechTestDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PixelPet-SpeechTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    private func configureSpeechChild(_ child: Process, script: String, file: URL) -> Process {
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", script, "PixelPet-SpeechTests", file.path]
        return child
    }
}

@MainActor
private final class NativeSpeechTestSession {
    private var waiter: CheckedContinuation<Void, Never>?
    private(set) var abortCount = 0
    private(set) var collectedPartialResult = false

    func waitForAbort() async {
        guard abortCount == 0 else { return }
        // Mimic analysis waiting for explicit framework abort even after task cancellation.
        await withCheckedContinuation { waiter = $0 }
    }

    func collectPartialResult() -> OfflineSpeechProbe.Measurement {
        collectedPartialResult = true
        return OfflineSpeechProbe.Measurement(text: "你好", firstText: .milliseconds(10), total: .milliseconds(20))
    }

    func abort() {
        XCTAssertFalse(Task.isCancelled, "Analyzer teardown must survive caller cancellation")
        abortCount += 1
        waiter?.resume()
        waiter = nil
    }
}
