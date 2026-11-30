import Foundation

struct AppContextRules {
    var work: Set<String> = [
        "com.apple.dt.xcode", "com.microsoft.vscode", "com.todesktop.230313mzl4w4u92",
        "com.apple.terminal", "com.googlecode.iterm2", "dev.warp.warp-stable",
        "notion.id", "md.obsidian", "com.apple.iwork.pages", "com.apple.iwork.numbers",
        "com.apple.iwork.keynote", "com.microsoft.word", "com.microsoft.excel",
        "com.microsoft.powerpoint", "com.bytedance.ee.lark", "com.bytedance.macos.feishu",
        "com.laiwang.dingtalk", "com.figma.desktop"
    ]
    var video: Set<String> = [
        "com.colliderli.iina", "org.videolan.vlc", "com.apple.quicktimeplayerx", "com.apple.tv",
        "com.bilibili.bilimac", "com.iqiyi.iqiyi-mac", "com.tencent.qqlive"
    ]
    var music: Set<String> = [
        "com.apple.music", "com.spotify.client", "com.netease.163music", "com.tencent.qqmusicmac",
        "com.kugou.kugoumac"
    ]
    var browsers: Set<String> = [
        "com.google.chrome", "com.apple.safari", "company.thebrowser.browser",
        "com.microsoft.edgemac", "org.mozilla.firefox"
    ]
    var games: Set<String> = [
        "com.valvesoftware.steam", "com.epicgames.launcher"
    ]
    var videoKeywords = ["bilibili", "哔哩哔哩", "youtube", "netflix", "爱奇艺", "腾讯视频", "优酷"]
    var musicKeywords = ["spotify", "网易云", "apple music", "youtube music", "qq 音乐", "qq音乐", "kugou"]
    var workKeywords = [
        "github", "gitlab", "figma", "notion", "飞书", "feishu", "lark",
        "语雀", "yuque", "linear", "jira", "google docs", "docs.google",
        "chatgpt", "claude", "gemini", "stack overflow", "mdn",
        "localhost", "127.0.0.1", "vercel", "supabase", "cloudflare", "xcode"
    ]

    func appSignal(bundleID: String?) -> PetContextSignal? {
        guard let id = bundleID?.lowercased() else { return nil }
        if work.contains(id) { return .working }
        if video.contains(id) { return .watchingVideo }
        if music.contains(id) { return .listeningToMusic }
        return nil
    }

    func isSupportedBrowser(_ bundleID: String?) -> Bool {
        bundleID.map { browsers.contains($0.lowercased()) } ?? false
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
