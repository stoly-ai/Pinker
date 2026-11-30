import Foundation

enum DialogueScene: String, CaseIterable, Equatable {
    case click, petting, idle, overwork
    case appWorking, appVideo, appMusic, appBrowsing
    case morning, meal, lateNight

    var pose: String {
        switch self {
        case .click, .morning: "waving"
        case .petting: "jumping"
        case .idle: "play_phone"
        case .overwork: "failed"
        case .appWorking: "review"
        case .appVideo: "watch_tv"
        case .appMusic: "strumming_guitar"
        case .appBrowsing: "play_phone"
        case .meal: "eat"
        case .lateNight: "waiting"
        }
    }
}

struct DialogueBook: Equatable {
    var lines: [DialogueScene: [String]]

    func lines(for scene: DialogueScene, fallback: DialogueBook) -> [String] {
        let own = lines[scene] ?? []
        return own.isEmpty ? (fallback.lines[scene] ?? []) : own
    }

    static let fallback = DialogueBook(lines: [
        .click: ["怎么了呢？", "你无聊了吗？要找我玩吗？", "我在呀，找我玩吗？"],
        .petting: ["这样很安心。", "谢谢你摸我。", "我在。"],
        .idle: ["你还在吗？", "发呆呢，还是离开一会儿？", "我在这儿等你。"],
        .overwork: ["忙了好一会儿，喝口水吧。", "看看远处，活动一下。", "先歇两分钟也好。"],
        .appWorking: ["在忙呢。我安静陪着。", "慢慢来就好。", "写累了就停一下。"],
        .appVideo: ["看起来好好看。", "我安静坐着，你继续看。", "看到喜欢的可以停一下。"],
        .appMusic: ["这首好听。", "我轻轻跟着听。", "音乐刚好。"],
        .appBrowsing: ["在找东西吗？", "看累了就歇会儿。", "我陪着你。"],
        .morning: ["早上好。", "新的一天，慢慢来。", "先喝口水吧。"],
        .meal: ["到饭点了，去吃饭吧。", "先吃点东西。", "吃完再继续。"],
        .lateNight: ["太晚了，早点睡吧。", "眼睛该休息了。", "明天再说也来得及。"]
    ])
}

enum DialogueCatalog {
    static let maximumBytes = 64 * 1024

    static func load(from directory: URL) -> DialogueBook? {
        let root = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard root >= 0 else { return nil }
        defer { close(root) }
        guard let data = try? PetPackLoader.readBounded("dialogues.json", root: root, limit: maximumBytes),
              let raw = try? JSONDecoder().decode([String: [String]].self, from: data) else { return nil }
        var lines: [DialogueScene: [String]] = [:]
        for scene in DialogueScene.allCases {
            let values = (raw[scene.rawValue] ?? []).compactMap(sanitize)
            if !values.isEmpty { lines[scene] = values }
        }
        return lines.isEmpty ? nil : DialogueBook(lines: lines)
    }

    static func book(forImported directory: URL?) -> DialogueBook {
        if let directory, let loaded = load(from: directory) { return loaded }
        return .fallback
    }

    static func dialoguesStamp(directory: URL?) -> Date? {
        guard let directory else { return nil }
        let url = directory.appendingPathComponent("dialogues.json")
        return try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    static func shouldResetRotation(previousDirectory: URL?, previousBook: DialogueBook,
                                    directory: URL?, book: DialogueBook) -> Bool {
        previousDirectory?.path != directory?.path || previousBook != book
    }

    static func bundled(in bundle: Bundle = .main) -> DialogueBook {
        guard let root = bundle.resourceURL?.appendingPathComponent("Skins/DefaultBocchi"),
              let book = load(from: root) else { return .fallback }
        return book
    }

    private static func sanitize(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80, !trimmed.contains("\n") else { return nil }
        return trimmed
    }
}

struct DialogueRotator: Equatable {
    private var remaining: [DialogueScene: [String]] = [:]

    mutating func reset() { remaining.removeAll() }

    mutating func next(_ scene: DialogueScene, from book: DialogueBook,
                       random: (Int) -> Int = { upper in Int.random(in: 0..<upper) }) -> String {
        let pool = book.lines(for: scene, fallback: .fallback)
        guard !pool.isEmpty else { return "……" }
        if remaining[scene]?.isEmpty != false {
            remaining[scene] = Self.shuffled(pool, random: random)
        }
        return remaining[scene]?.removeFirst() ?? pool[0]
    }

    private static func shuffled(_ lines: [String], random: (Int) -> Int) -> [String] {
        var copy = lines
        guard copy.count > 1 else { return copy }
        for index in stride(from: copy.count - 1, through: 1, by: -1) {
            let swap = random(index + 1)
            copy.swapAt(index, swap)
        }
        return copy
    }
}
