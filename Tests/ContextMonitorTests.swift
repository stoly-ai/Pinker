import Foundation
import XCTest
@testable import PixelPet

final class ContextMonitorTests: XCTestCase {
    func testRulesDistinguishWorkMediaAndBrowserAudioOrIdle() {
        let rules = AppContextRules()
        XCTAssertEqual(rules.appSignal(bundleID: "com.apple.dt.Xcode"), .working)
        XCTAssertEqual(rules.appSignal(bundleID: "org.videolan.vlc"), .watchingVideo)
        XCTAssertEqual(rules.appSignal(bundleID: "com.apple.Music"), .listeningToMusic)
        for browser in ["com.google.Chrome", "com.apple.Safari", "company.thebrowser.Browser",
                        "com.microsoft.edgemac", "org.mozilla.firefox", "com.citrolabs.ego.lite"] {
            XCTAssertTrue(rules.isSupportedBrowser(browser))
            XCTAssertNil(rules.appSignal(bundleID: browser))
        }
        XCTAssertEqual(rules.browserSignal(title: "YouTube", idleSeconds: 0, audioActive: false), .watchingVideo)
        XCTAssertEqual(rules.browserSignal(title: "YouTube", idleSeconds: 10, audioActive: false), .watchingVideo)
        XCTAssertEqual(rules.browserSignal(title: "哔哩哔哩 (゜-゜)つロ 干杯~-bilibili", idleSeconds: 0, audioActive: false), .watchingVideo)
        XCTAssertEqual(rules.browserSignal(title: "某番剧第 1 集 - 哔哩哔哩", idleSeconds: 0, audioActive: false), .watchingVideo)
        XCTAssertEqual(rules.browserSignal(title: "哔哩哔哩", idleSeconds: 0, audioActive: false), .watchingVideo)
        XCTAssertEqual(rules.browserSignal(title: "哔哩哔哩", idleSeconds: 0, audioActive: true), .watchingVideo)
        XCTAssertEqual(rules.browserSignal(title: "Spotify", idleSeconds: 0, audioActive: false), .listeningToMusic)
        XCTAssertEqual(rules.browserSignal(title: "stoly-ai/PixelPet - GitHub", idleSeconds: 0, audioActive: false), .working)
        XCTAssertEqual(rules.browserSignal(title: "Fix YouTube embed · Issue #1 · GitHub", idleSeconds: 30, audioActive: false), .working)
        XCTAssertEqual(rules.browserSignal(title: "Xcode Tutorial - YouTube", idleSeconds: 0, audioActive: true), .watchingVideo)
        XCTAssertEqual(rules.browserSignal(title: "Xcode Tutorial - YouTube", idleSeconds: 0, audioActive: false), .working)
        XCTAssertEqual(rules.browserSignal(title: "GitHub - Spotify API · Issue #42", idleSeconds: 0, audioActive: false), .working)
        XCTAssertEqual(rules.browserSignal(title: "某小众网课站点", idleSeconds: 0, audioActive: true, isMeeting: false), .watchingVideo)
        XCTAssertNil(rules.browserSignal(title: "Meet - abc-defg-hij", idleSeconds: 0, audioActive: true, isMeeting: true))
        XCTAssertNil(rules.browserSignal(title: "YouTube - Meeting", idleSeconds: 30, audioActive: true, isMeeting: true))
        XCTAssertNil(rules.browserSignal(title: "Untitled", idleSeconds: 90, audioActive: false))
        XCTAssertTrue(rules.isGame(bundleID: "com.valvesoftware.steam"))
        XCTAssertTrue(rules.isGame(bundleID: "studio.example.game", category: "public.app-category.games"))
        XCTAssertFalse(rules.isGame(bundleID: "com.apple.Safari", category: "public.app-category.productivity"))
        XCTAssertEqual(rules.appSignal(bundleID: "com.google.antigravity"), .working)
        XCTAssertEqual(rules.appSignal(bundleID: "com.anysphere.sand"), .working)
        XCTAssertEqual(rules.appSignal(bundleID: "com.electron.lark"), .working)
        XCTAssertEqual(rules.appSignal(bundleID: "com.jetbrains.intellij"), .working)
        XCTAssertEqual(rules.appSignal(bundleID: "com.cursor.cursor"), .working)
        XCTAssertEqual(rules.appSignal(bundleID: "dev.zed.zed"), .working)
        XCTAssertEqual(rules.appSignal(bundleID: "com.exafunction.windsurf"), .working)
        XCTAssertEqual(rules.appSignal(bundleID: "com.trae.app"), .working)
        XCTAssertEqual(rules.appSignal(bundleID: "com.bytedance.trae"), .working)
        XCTAssertEqual(rules.appSignal(bundleID: "com.microsoft.vscodeinsiders"), .working)
        XCTAssertEqual(
            rules.appSignal(bundleID: "dev.example.unknownide",
                            category: "public.app-category.developer-tools"),
            .working
        )
        XCTAssertTrue(rules.isOwnApp("ai.stoly.PixelPet"))
        XCTAssertTrue(rules.isDesktopShell("com.apple.finder"))
        XCTAssertTrue(rules.isDesktopShell("com.apple.dock"))
    }

    @MainActor
    func testTitleIsReadOnlyForTrustedBrowserAndNeverAppearsInDefaults() throws {
        let marker = UUID().uuidString
        let defaultsBefore = UserDefaults.standard.dictionaryRepresentation()
        var frontmost = ContextMonitor.Foreground(bundleID: "com.apple.dt.Xcode", pid: 51)
        var trusted = false
        var trustChecks = 0
        var reads = 0
        var signals: [PetContextSignal?] = []
        let sources = ContextMonitor.Sources(foreground: { frontmost }, isTrusted: {
            trustChecks += 1
            return trusted
        }, windowTitle: { pid in
            reads += 1
            XCTAssertEqual(pid, 99)
            return "YouTube \(marker)"
        }, idleSeconds: { 41 }, outputActiveForApp: { _, _ in false }, isMeeting: { false })
        let monitor = ContextMonitor(sources: sources) { signals.append($0) }
        monitor.start()
        defer { monitor.stop() }
        XCTAssertEqual(signals, [.working])
        XCTAssertEqual(trustChecks, 0)

        frontmost = ContextMonitor.Foreground(bundleID: "com.apple.Safari", pid: 99)
        monitor.refreshForeground()
        XCTAssertEqual(trustChecks, 1)
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(signals, [.working, nil])

        trusted = true
        monitor.refreshForeground()
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(signals, [.working, nil, .watchingVideo])
        let before = try PropertyListSerialization.data(fromPropertyList: defaultsBefore, format: .xml, options: 0)
        let after = try PropertyListSerialization.data(fromPropertyList: UserDefaults.standard.dictionaryRepresentation(),
                                                       format: .xml, options: 0)
        XCTAssertNil(before.range(of: Data(marker.utf8)))
        XCTAssertNil(after.range(of: Data(marker.utf8)))
        monitor.stop()
        monitor.refreshForeground()
        XCTAssertEqual(reads, 1)
    }

    @MainActor
    func testSpeakingMasksAudioButPreservesOtherBrowserSignals() {
        var title = "YouTube"
        var audioReads = 0
        var signals: [PetContextSignal?] = []
        let monitor = ContextMonitor(sources: .init(
            foreground: { .init(bundleID: "com.google.chrome", pid: 21) },
            isTrusted: { true },
            windowTitle: { _ in title },
            idleSeconds: { 0 },
            outputActiveForApp: { _, _ in
                audioReads += 1
                return true
            },
            isMeeting: { false }
        )) { signals.append($0) }
        monitor.start()
        defer { monitor.stop() }
        XCTAssertEqual(signals, [.watchingVideo])
        XCTAssertEqual(audioReads, 1)

        monitor.suppressAudio(true)
        monitor.refreshForeground()
        XCTAssertEqual(signals, [.watchingVideo])
        XCTAssertEqual(audioReads, 1)
        title = "Spotify"
        monitor.refreshForeground()
        XCTAssertEqual(signals, [.watchingVideo, .listeningToMusic])
        XCTAssertEqual(audioReads, 1)
    }

    @MainActor
    func testBackgroundMusicTriggersWhenIdleAndDoesNotOverrideWorking() {
        var frontmost = ContextMonitor.Foreground(bundleID: "com.apple.finder", pid: 10)
        var activeBundles: Set<String> = ["com.spotify.client"]
        var signals: [PetContextSignal?] = []
        let monitor = ContextMonitor(sources: .init(
            foreground: { frontmost },
            isTrusted: { true },
            windowTitle: { _ in nil },
            idleSeconds: { 0 },
            outputActiveForApp: { _, _ in false },
            activeOutputBundleIDs: { activeBundles }
        )) { signals.append($0) }
        monitor.start()
        defer { monitor.stop() }
        XCTAssertEqual(signals, [.listeningToMusic])

        frontmost = ContextMonitor.Foreground(bundleID: "com.apple.dt.Xcode", pid: 20)
        monitor.refreshForeground()
        XCTAssertEqual(signals, [.listeningToMusic, .working])

        activeBundles = []
        frontmost = ContextMonitor.Foreground(bundleID: "com.apple.finder", pid: 10)
        monitor.refreshForeground()
        XCTAssertEqual(signals, [.listeningToMusic, .working, nil])

        activeBundles = ["com.netease.163music"]
        monitor.refreshForeground()
        XCTAssertEqual(signals, [.listeningToMusic, .working, nil, .listeningToMusic])

        monitor.suppressAudio(true)
        XCTAssertEqual(signals, [.listeningToMusic, .working, nil, .listeningToMusic, nil])
    }

    @MainActor
    func testOwnAppKeepsForegroundAndDesktopShellClearsToIdle() {
        var frontmost = ContextMonitor.Foreground(bundleID: "com.apple.dt.Xcode", pid: 20)
        var signals: [PetContextSignal?] = []
        let monitor = ContextMonitor(sources: .init(
            foreground: { frontmost },
            isTrusted: { true },
            windowTitle: { _ in nil },
            idleSeconds: { 0 },
            outputActiveForApp: { _, _ in false },
            activeOutputBundleIDs: { [] }
        )) { signals.append($0) }
        monitor.start()
        defer { monitor.stop() }
        XCTAssertEqual(signals, [.working])
        XCTAssertEqual(monitor.lastSnapshot.bundleID, "com.apple.dt.Xcode")

        frontmost = ContextMonitor.Foreground(bundleID: "ai.stoly.PixelPet", pid: 1)
        monitor.refreshForeground()
        XCTAssertEqual(signals, [.working])
        XCTAssertEqual(monitor.lastSnapshot.bundleID, "com.apple.dt.Xcode")

        frontmost = ContextMonitor.Foreground(bundleID: "com.apple.finder", pid: 10)
        monitor.refreshForeground()
        XCTAssertEqual(signals, [.working, nil])
        XCTAssertNil(monitor.lastSnapshot.bundleID)
    }

    @MainActor
    func testUntrustedBrowserForegroundAudioSignalsVideo() {
        let monitor = ContextMonitor(sources: .init(
            foreground: { .init(bundleID: "com.apple.Safari", pid: 88) },
            isTrusted: { false },
            windowTitle: { _ in nil },
            idleSeconds: { 0 },
            outputActiveForApp: { _, _ in true },
            isMeeting: { false }
        )) { _ in }
        monitor.start()
        defer { monitor.stop() }
        XCTAssertEqual(monitor.lastSnapshot.signal, .watchingVideo)
    }

    @MainActor
    func testUntrustedBrowserMutedDoesNotSignalVideo() {
        let monitor = ContextMonitor(sources: .init(
            foreground: { .init(bundleID: "com.apple.Safari", pid: 88) },
            isTrusted: { false },
            windowTitle: { _ in nil },
            idleSeconds: { 0 },
            outputActiveForApp: { _, _ in false },
            activeOutputBundleIDs: { [] },
            isMeeting: { false }
        )) { _ in }
        monitor.start()
        defer { monitor.stop() }
        XCTAssertNil(monitor.lastSnapshot.signal)
    }

    @MainActor
    func testUntrustedBrowserAudioSuppressedDoesNotSignalVideo() {
        let monitor = ContextMonitor(sources: .init(
            foreground: { .init(bundleID: "com.apple.Safari", pid: 88) },
            isTrusted: { false },
            windowTitle: { _ in nil },
            idleSeconds: { 0 },
            outputActiveForApp: { _, _ in true },
            isMeeting: { false }
        )) { _ in }
        monitor.start()
        monitor.suppressAudio(true)
        defer { monitor.stop() }
        XCTAssertNil(monitor.lastSnapshot.signal)
    }

    @MainActor
    func testUntrustedBrowserMeetingBlocksAudioFallback() {
        let monitor = ContextMonitor(sources: .init(
            foreground: { .init(bundleID: "com.apple.Safari", pid: 88) },
            isTrusted: { false },
            windowTitle: { _ in nil },
            idleSeconds: { 0 },
            outputActiveForApp: { _, _ in true },
            isMeeting: { true }
        )) { _ in }
        monitor.start()
        defer { monitor.stop() }
        XCTAssertNil(monitor.lastSnapshot.signal)
    }

    @MainActor
    func testBrowserOutputWithoutReadableTitleSignalsVideo() {
        let monitor = ContextMonitor(sources: .init(
            foreground: { .init(bundleID: "com.citrolabs.ego.lite", pid: 77) },
            isTrusted: { true },
            windowTitle: { _ in nil },
            idleSeconds: { 0 },
            outputActiveForApp: { _, _ in true },
            isMeeting: { false }
        )) { _ in }
        monitor.start()
        defer { monitor.stop() }
        XCTAssertEqual(monitor.lastSnapshot.signal, .watchingVideo)
        XCTAssertEqual(monitor.lastSnapshot.bundleID, "com.citrolabs.ego.lite")
    }

    @MainActor
    func testPlainBrowserToFinderNotifiesEvenWhenSignalStaysNil() {
        var frontmost = ContextMonitor.Foreground(bundleID: "com.apple.Safari", pid: 40)
        var title = "Home"
        var callbacks = 0
        let monitor = ContextMonitor(sources: .init(
            foreground: { frontmost },
            isTrusted: { true },
            windowTitle: { _ in title },
            idleSeconds: { 0 },
            outputActiveForApp: { _, _ in false },
            activeOutputBundleIDs: { [] }
        )) { _ in callbacks += 1 }
        monitor.start()
        defer { monitor.stop() }
        XCTAssertEqual(callbacks, 1)
        XCTAssertEqual(monitor.lastSnapshot.bundleID, "com.apple.Safari")
        XCTAssertNil(monitor.lastSnapshot.signal)

        frontmost = ContextMonitor.Foreground(bundleID: "com.apple.finder", pid: 10)
        monitor.refreshForeground()
        XCTAssertEqual(callbacks, 2)
        XCTAssertNil(monitor.lastSnapshot.bundleID)
        XCTAssertNil(monitor.lastSnapshot.signal)
    }
}
