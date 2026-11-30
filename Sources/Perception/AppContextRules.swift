import Foundation

struct AppContextRules {
    var work: Set<String> = [
        "com.apple.dt.xcode", "com.microsoft.vscode", "com.microsoft.vscodeinsiders",
        "com.todesktop.230313mzl4w4u92", "com.cursor.cursor", "dev.zed.zed",
        "com.google.antigravity", "com.exafunction.windsurf",
        "com.apple.terminal", "com.googlecode.iterm2", "dev.warp.warp-stable",
        "notion.id", "md.obsidian", "com.apple.notes", "com.apple.textedit",
        "com.apple.iwork.pages", "com.apple.iwork.numbers", "com.apple.iwork.keynote",
        "com.microsoft.word", "com.microsoft.excel", "com.microsoft.powerpoint",
        "com.kingsoft.wpsoffice.mac", "com.bytedance.ee.lark", "com.bytedance.macos.feishu",
        "com.bytedance.trae", "com.electron.lark", "com.larksuite.lark", "com.larksuite.messenger",
        "com.laiwang.dingtalk", "com.figma.desktop", "com.adobe.photoshop",
        "com.bohemiancoding.sketch3", "com.apple.dt.playground",
        "com.sublimetext.4", "com.panic.nova", "com.barebones.bbedit",
    ]
    var video: Set<String> = [
        "com.colliderli.iina", "org.videolan.vlc", "io.mpv", "com.apple.quicktimeplayerx",
        "com.apple.tv", "com.bilibili.bilimac", "tv.danmaku.bilianimac",
        "com.iqiyi.iqiyi-mac", "com.tencent.qqlive", "com.firecore.infuse",
        "com.google.youtube",
    ]
    var music: Set<String> = [
        "com.apple.music", "com.spotify.client", "com.netease.163music", "com.tencent.qqmusicmac",
        "com.kugou.kugoumac",
    ]
    var browsers: Set<String> = [
        "com.google.chrome", "com.apple.safari", "company.thebrowser.browser",
        "company.thebrowser.dia", "com.microsoft.edgemac", "org.mozilla.firefox",
        "com.brave.browser", "com.kagi.orion", "com.operasoftware.opera",
        "com.vivaldi.vivaldi", "com.duckduckgo.macos.browser",
        "com.apple.safaritechnologypreview",
    ]
    var games: Set<String> = [
        "com.valvesoftware.steam", "com.epicgames.launcher", "com.riotgames.leagueoflegends",
        "com.blizzard.worldofwarcraft", "com.mojang.minecraftlauncher",
    ]
    var videoKeywords = ["bilibili", "哔哩哔哩", "youtube", "netflix", "爱奇艺", "腾讯视频", "优酷"]
    var musicKeywords = ["spotify", "网易云", "apple music", "youtube music", "qq 音乐", "qq音乐", "kugou"]
    var workKeywords = [
        "github", "gitlab", "figma", "notion", "飞书", "feishu", "lark",
        "语雀", "yuque", "linear", "jira", "google docs", "docs.google",
        "chatgpt", "claude", "gemini", "stack overflow", "mdn",
        "localhost", "127.0.0.1", "vercel", "supabase", "cloudflare", "xcode"
    ]

    private let workPrefixes = [
        "com.jetbrains.", "com.microsoft.vscode", "com.todesktop.",
        "com.electron.lark", "com.larksuite.", "com.bytedance.",
        "com.anysphere.", "com.trae.", "com.exafunction.", "com.cursor.",
    ]
    private let desktopShells: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.loginwindow",
    ]
    private let browserPrefixes = [
        "com.google.chrome", "org.mozilla.firefox", "com.brave.browser",
        "com.microsoft.edgemac", "company.thebrowser.", "com.operasoftware.opera",
        "com.vivaldi.",
    ]
    private let ownBundles: Set<String> = ["ai.stoly.pixelpet", "ai.stoly.pixelpettests"]

    func isOwnApp(_ bundleID: String?) -> Bool {
        bundleID.map { ownBundles.contains($0.lowercased()) } ?? false
    }

    func isDesktopShell(_ bundleID: String?) -> Bool {
        bundleID.map { desktopShells.contains($0.lowercased()) } ?? false
    }

    func appSignal(bundleID: String?, category: String? = nil) -> PetContextSignal? {
        if isGame(bundleID: bundleID, category: category) { return nil }
        if isSupportedBrowser(bundleID) { return nil }
        if let id = bundleID?.lowercased() {
            if work.contains(id) || workPrefixes.contains(where: { id.hasPrefix($0) }) {
                return .working
            }
            if video.contains(id) { return .watchingVideo }
            if music.contains(id) { return .listeningToMusic }
        }
        guard let category else { return nil }
        let kind = category.lowercased()
        if kind.contains("developer-tools") { return .working }
        if kind.contains("productivity") { return .working }
        if kind.contains("business") { return .working }
        if kind.contains("video") { return .watchingVideo }
        if kind.contains("music") { return .listeningToMusic }
        return nil
    }

    func isSupportedBrowser(_ bundleID: String?) -> Bool {
        guard let id = bundleID?.lowercased() else { return false }
        return browsers.contains(id) || browserPrefixes.contains(where: { id.hasPrefix($0) })
    }

    func isGame(bundleID: String?, category: String? = nil) -> Bool {
        if let category, category.lowercased().contains("app-category.games") { return true }
        guard let id = bundleID?.lowercased() else { return false }
        return games.contains(id)
    }

    static func category(from bundleURL: URL?) -> String? {
        guard let bundleURL else { return nil }
        return Bundle(url: bundleURL)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
    }

    func browserSignal(title: String?, idleSeconds: TimeInterval,
                       audioActive: @autoclosure () -> Bool,
                       isMeeting: Bool = false) -> PetContextSignal? {
        guard let title else { return nil }
        let normalized = title.lowercased()
        func matches(_ text: String, keyword: String) -> Bool {
            !keyword.isEmpty && text.contains(keyword.lowercased())
        }
        func classifyTail(_ text: String, allowVideo: Bool) -> (matched: Bool, signal: PetContextSignal?) {
            if musicKeywords.contains(where: { matches(text, keyword: $0) }) { return (true, .listeningToMusic) }
            if workKeywords.contains(where: { matches(text, keyword: $0) }) { return (true, .working) }
            if videoKeywords.contains(where: { matches(text, keyword: $0) }) {
                guard allowVideo else { return (true, nil) }
                return (true, (idleSeconds >= 10 || audioActive()) ? .watchingVideo : nil)
            }
            return (false, nil)
        }

        let allowVideo = !isMeeting
        let separators = [" - ", " — ", " | ", " · "]
        if let tail = separators.compactMap({ normalized.components(separatedBy: $0).last }).min(by: { $0.count < $1.count }),
           tail != normalized {
            let tailResult = classifyTail(tail, allowVideo: allowVideo)
            if tailResult.matched {
                return tailResult.signal
            }
        }

        if workKeywords.contains(where: { matches(normalized, keyword: $0) }) { return .working }
        if musicKeywords.contains(where: { matches(normalized, keyword: $0) }) { return .listeningToMusic }
        if allowVideo, videoKeywords.contains(where: { matches(normalized, keyword: $0) }) {
            return (idleSeconds >= 10 || audioActive()) ? .watchingVideo : nil
        }
        if allowVideo, audioActive() { return .watchingVideo }
        return nil
    }
}
