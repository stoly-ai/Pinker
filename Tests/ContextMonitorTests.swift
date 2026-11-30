import Foundation
import XCTest
@testable import PixelPet

final class ContextMonitorTests: XCTestCase {
    func testRulesDistinguishWorkMediaAndBrowserAudioOrIdle() {
        let rules = AppContextRules()
        XCTAssertEqual(rules.appSignal(bundleID: "com.apple.dt.Xcode"), .working)
        XCTAssertEqual(rules.appSignal(bundleID: "org.videolan.vlc"), .watchingVideo)
        XCTAssertEqual(rules.appSignal(bundleID: "com.apple.Music"), .listeningToMusic)
        XCTAssertEqual(rules.appSignal(bundleID: "dev.zed.zed", category: "public.app-category.developer-tools"),
                       .working)
        XCTAssertEqual(rules.appSignal(bundleID: "com.apple.Notes", category: "public.app-category.productivity"),
                       .working)
        XCTAssertNil(rules.appSignal(bundleID: "com.apple.Safari", category: "public.app-category.productivity"))
        XCTAssertTrue(rules.isOwnApp("ai.stoly.PixelPet"))
        for browser in ["com.google.Chrome", "com.apple.Safari", "company.thebrowser.Browser",
                        "com.microsoft.edgemac", "org.mozilla.firefox", "com.brave.Browser",
                        "com.google.Chrome.canary"] {
            XCTAssertTrue(rules.isSupportedBrowser(browser))
            XCTAssertNil(rules.appSignal(bundleID: browser))
        }
        XCTAssertEqual(rules.appSignal(bundleID: "com.electron.lark"), .working)
        XCTAssertEqual(rules.appSignal(bundleID: "studio.lark.client", category: "public.app-category.business"),
                       .working)
        XCTAssertTrue(rules.isDesktopShell("com.apple.finder"))
        XCTAssertEqual(rules.browserSignal(title: "YouTube", idleSeconds: 0, audioActive: false), .watchingVideo)
        XCTAssertEqual(rules.browserSignal(title: "哔哩哔哩", idleSeconds: 0, audioActive: false), .watchingVideo)
        XCTAssertEqual(rules.browserSignal(title: "Spotify", idleSeconds: 0, audioActive: false), .listeningToMusic)
        XCTAssertNil(rules.browserSignal(title: "Untitled", idleSeconds: 90, audioActive: true))
        XCTAssertTrue(BrowserAudioAttribution.isHelper(audioBundle: "com.google.chrome.helper",
                                                       frontBundle: "com.google.chrome"))
        XCTAssertTrue(BrowserAudioAttribution.isHelper(audioBundle: "com.google.chrome",
                                                       frontBundle: "com.google.chrome"))
        XCTAssertFalse(BrowserAudioAttribution.isHelper(audioBundle: "com.google.chrome",
                                                        frontBundle: "com.google.chrome.canary"))
        XCTAssertFalse(BrowserAudioAttribution.isHelper(audioBundle: "com.google.chrome.canary",
                                                        frontBundle: "com.google.chrome"))
        XCTAssertFalse(BrowserAudioAttribution.isHelper(audioBundle: "com.google.Chrome.canary.gpu",
                                                        frontBundle: "com.google.chrome"))
        XCTAssertTrue(BrowserAudioAttribution.isHelper(audioBundle: "com.google.chrome.canary.gpu",
                                                       frontBundle: "com.google.chrome.canary"))
        XCTAssertTrue(BrowserAudioAttribution.isHelper(audioBundle: "com.google.chrome.helper.plugin",
                                                       frontBundle: "com.google.chrome"))
        XCTAssertTrue(rules.isGame(bundleID: "com.valvesoftware.steam"))
        XCTAssertTrue(rules.isGame(bundleID: "studio.example.game", category: "public.app-category.games"))
        XCTAssertFalse(rules.isGame(bundleID: "com.apple.Safari", category: "public.app-category.productivity"))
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
        }, idleSeconds: { 41 }, externalAudio: { false }, hasOnscreenWindows: { _ in true })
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
        var signals: [PetContextSignal?] = []
        let monitor = ContextMonitor(sources: .init(
            foreground: { .init(bundleID: "com.google.chrome", pid: 21) },
            isTrusted: { true },
            windowTitle: { _ in title },
            idleSeconds: { 0 },
            externalAudio: { true },
            hasOnscreenWindows: { _ in true }
        )) { signals.append($0) }
        monitor.start()
        defer { monitor.stop() }
        XCTAssertEqual(signals, [.watchingVideo])

        monitor.suppressAudio(true)
        monitor.refreshForeground()
        XCTAssertEqual(signals, [.watchingVideo])
        title = "Untitled"
        monitor.refreshForeground()
        XCTAssertEqual(signals, [.watchingVideo, nil])
        title = "Spotify"
        monitor.refreshForeground()
        XCTAssertEqual(signals, [.watchingVideo, nil, .listeningToMusic])
    }

    @MainActor
    func testUntrustedBrowserWithExternalAudioCountsAsVideo() {
        var signals: [PetContextSignal?] = []
        let monitor = ContextMonitor(sources: .init(
            foreground: { .init(bundleID: "com.google.chrome", pid: 8) },
            isTrusted: { false },
            windowTitle: { _ in XCTFail("Untrusted browsers must not read titles"); return nil },
            idleSeconds: { 0 },
            externalAudio: { true },
            hasOnscreenWindows: { _ in true },
            outputActiveForApp: { pid, bundle in
                XCTAssertEqual(pid, 8)
                XCTAssertEqual(bundle, "com.google.chrome")
                return true
            }
        )) { signals.append($0) }
        monitor.start()
        defer { monitor.stop() }
        XCTAssertEqual(signals, [.watchingVideo])
    }

    @MainActor
    func testUntrustedBrowserIgnoresUnrelatedSystemAudio() {
        var signals: [PetContextSignal?] = []
        let monitor = ContextMonitor(sources: .init(
            foreground: { .init(bundleID: "com.apple.Safari", pid: 8) },
            isTrusted: { false },
            windowTitle: { _ in XCTFail("Untrusted browsers must not read titles"); return nil },
            idleSeconds: { 0 },
            externalAudio: { true },
            hasOnscreenWindows: { _ in true },
            outputActiveForApp: { _, _ in false }
        )) { signals.append($0) }
        monitor.start()
        defer { monitor.stop() }
        XCTAssertEqual(signals, [nil])
    }

    @MainActor
    func testOwnAppFrontmostKeepsThePreviousForeignApp() {
        var frontmost = ContextMonitor.Foreground(bundleID: "com.apple.dt.Xcode", pid: 11)
        var signals: [PetContextSignal?] = []
        let monitor = ContextMonitor(sources: .init(
            foreground: { frontmost },
            isTrusted: { false },
            windowTitle: { _ in nil },
            idleSeconds: { 0 },
            externalAudio: { false },
            hasOnscreenWindows: { _ in true }
        )) { signals.append($0) }
        monitor.start()
        defer { monitor.stop() }
        XCTAssertEqual(signals, [.working])
        frontmost = .init(bundleID: "ai.stoly.PixelPet", pid: 1)
        monitor.refreshForeground()
        XCTAssertEqual(signals, [.working])
    }

    @MainActor
    func testFinderAndMinimizedAppsReturnToIdle() {
        var frontmost = ContextMonitor.Foreground(bundleID: "com.apple.dt.Xcode", pid: 11)
        var onscreen = true
        var signals: [PetContextSignal?] = []
        let monitor = ContextMonitor(sources: .init(
            foreground: { frontmost },
            isTrusted: { false },
            windowTitle: { _ in nil },
            idleSeconds: { 0 },
            externalAudio: { false },
            hasOnscreenWindows: { _ in onscreen }
        )) { signals.append($0) }
        monitor.start()
        defer { monitor.stop() }
        XCTAssertEqual(signals, [.working])

        frontmost = .init(bundleID: "com.apple.finder", pid: 2)
        monitor.refreshForeground()
        XCTAssertEqual(signals, [.working, nil])

        frontmost = .init(bundleID: "com.apple.dt.Xcode", pid: 11)
        monitor.refreshForeground()
        XCTAssertEqual(signals, [.working, nil, .working])
        onscreen = false
        monitor.refreshForeground()
        XCTAssertEqual(signals, [.working, nil, .working, nil])
    }

    @MainActor
    func testBrowserToFinderAndMinimizeNotifyEvenWhenSignalStaysNil() {
        var frontmost = ContextMonitor.Foreground(bundleID: "com.apple.Safari", pid: 9)
        var onscreen = true
        var signals: [PetContextSignal?] = []
        let monitor = ContextMonitor(sources: .init(
            foreground: { frontmost },
            isTrusted: { false },
            windowTitle: { _ in nil },
            idleSeconds: { 90 },
            externalAudio: { false },
            hasOnscreenWindows: { _ in onscreen },
            outputActiveForApp: { _, _ in false }
        )) { signals.append($0) }
        monitor.start()
        defer { monitor.stop() }
        XCTAssertEqual(signals, [nil])

        frontmost = .init(bundleID: "com.apple.finder", pid: 2)
        monitor.refreshForeground()
        XCTAssertEqual(signals, [nil, nil])

        frontmost = .init(bundleID: "com.apple.Safari", pid: 9)
        monitor.refreshForeground()
        XCTAssertEqual(signals, [nil, nil, nil])
        onscreen = false
        monitor.refreshForeground()
        XCTAssertEqual(signals, [nil, nil, nil, nil])
    }
}
