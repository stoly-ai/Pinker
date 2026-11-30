import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum PetAction: String, CaseIterable, Codable {
    case idle, walk, work, media, talk, drag
    case sidePeek = "side_peek"
}

enum PetStandardAction: String, CaseIterable {
    case idle
    case runningRight = "running-right"
    case runningLeft = "running-left"
    case waving, jumping, failed, waiting, running, review
}

struct PetClip: Equatable {
    var start: [Int] = []
    var loop: [Int]
    var end: [Int] = []
    var frameDuration: Duration = .milliseconds(140)

    static func == (lhs: PetClip, rhs: PetClip) -> Bool {
        lhs.start == rhs.start && lhs.loop == rhs.loop && lhs.end == rhs.end
    }

    var withoutEnd: PetClip { PetClip(start: start, loop: loop, end: [], frameDuration: frameDuration) }

    func localFrameNumber(of global: Int) -> Int? {
        let all = start + loop + end
        guard let index = all.firstIndex(of: global) else { return nil }
        return index + 1
    }

    /// Immediate switches skip the current outro and the next intro so a grab can
    /// land on the held pose instead of replaying the wind-up.
    /// Staying on the same clip must not replay outro+intro, or a 24-frame action
    /// looks like it plays through once instead of looping the middle.
    static func playbackPrefix(from previous: PetClip?, to next: PetClip, immediate: Bool) -> [Int] {
        if immediate { return [] }
        if let previous, previous == next { return [] }
        return (previous?.end ?? []) + next.start
    }
}

enum PetClipLoopMode: Equatable {
    /// Waiting, thinking, idle, drag: stay on the middle until the pose changes.
    case forever
    /// Wave / jump: intro, one middle pass, then outro.
    case once
    /// Walk/run until the path ends, or sit/play until the time cap, then outro.
    case untilTold
}

enum PetClipPolicy {
    static let timedLoopSeconds: TimeInterval = 8

    static let sustainedScenePoses: Set<String> = [
        "watch_tv", "play_game", "review", "play_phone",
        "strumming_guitar", "strumming_guitar_2", "play_guitar",
    ]

    static func mode(for stateName: String?) -> PetClipLoopMode {
        switch stateName {
        case "walk", "walk_left", "run_left", "run_right": return .untilTold
        case "waving", "jumping": return .once
        case "watch_tv", "play_game", "play_guitar", "strumming_guitar",
             "strumming_guitar_2", "play_phone", "eat":
            return .untilTold
        default: return .forever
        }
    }

    static func timedLoopSeconds(for stateName: String?) -> TimeInterval? {
        switch stateName {
        case "watch_tv", "play_game", "play_guitar", "strumming_guitar",
             "strumming_guitar_2", "play_phone", "eat":
            return timedLoopSeconds
        default: return nil
        }
    }
}

/// 单次播放的循环策略，避免全局开关串扰桌面发呆与并行测试。
struct PetClipPlaybackOptions: Equatable {
    var loopMode: PetClipLoopMode
    var timedLoopSeconds: TimeInterval?

    static func forState(_ stateName: String?, companionSustain: Bool, restPeriod: Bool,
                         companionExiting: Bool = false) -> PetClipPlaybackOptions {
        if (companionSustain || companionExiting),
           let stateName, PetClipPolicy.sustainedScenePoses.contains(stateName) {
            return PetClipPlaybackOptions(loopMode: .untilTold, timedLoopSeconds: nil)
        }
        let mode = PetClipPolicy.mode(for: stateName)
        if restPeriod {
            return PetClipPlaybackOptions(loopMode: mode, timedLoopSeconds: nil)
        }
        return PetClipPlaybackOptions(loopMode: mode, timedLoopSeconds: PetClipPolicy.timedLoopSeconds(for: stateName))
    }
}

/// Authoritative 1-based inclusive loop ranges from `bocchi-loop-frames.pdf`.
enum BocchiLoopTable {
    static let packID = "bocchi-guitar-v2"
    static let ranges: [String: (start: Int, end: Int)] = [
        "walk_left": (10, 18),
        "run_left": (9, 17),
        "run_right": (9, 17),
        "drag": (6, 18),
        "watch_tv": (11, 19),
        "play_game": (8, 12),
        "play_guitar": (5, 21),
        "strumming_guitar": (3, 22),
        "strumming_guitar_2": (4, 22),
        "play_phone": (10, 18),
        "eat": (10, 18),
        "waiting": (6, 16),
        "review": (5, 17),
        "failed": (12, 15),
        "waving": (6, 14),
        "jumping": (3, 15)
    ]
    static let hopFrames: Set<Int> = [7, 8, 11, 12]
    static let hopLiftRatio: CGFloat = 2.0 / 5.0

    static func range(packID: String, state: String) -> (start: Int, end: Int)? {
        guard packID == Self.packID else { return nil }
        return ranges[state]
    }

    static func hopLift(spriteHeight: CGFloat) -> CGFloat {
        spriteHeight * hopLiftRatio
    }

    static let walkScreenFraction: CGFloat = 1.0 / 3.0
    static let runScreenFraction: CGFloat = 2.0 / 3.0

    static func travelBudget(running: Bool, screenWidth: CGFloat) -> CGFloat {
        screenWidth * (running ? runScreenFraction : walkScreenFraction)
    }
}

struct PetClipSequencer: Equatable {
    private(set) var prefix: [Int]
    let loop: [Int]
    private let suffix: [Int]
    private let mode: PetClipLoopMode
    private(set) var index = 0
    private(set) var looping = false
    private var finishing = false
    private var finishRequested = false
    private(set) var isFinished = false

    init(from previous: PetClip?, to next: PetClip, immediate: Bool, mode: PetClipLoopMode = .forever) {
        prefix = PetClip.playbackPrefix(from: previous, to: next, immediate: immediate)
        loop = next.loop
        self.mode = mode
        suffix = mode == .forever ? [] : next.end
        looping = prefix.isEmpty
        if looping, loop.isEmpty {
            enterSuffix()
        }
    }

    var current: Int? {
        if finishing {
            guard !suffix.isEmpty else { return loop.last ?? prefix.last }
            return suffix[min(index, suffix.count - 1)]
        }
        if looping {
            guard !loop.isEmpty else { return nil }
            return loop[index % loop.count]
        }
        return prefix.isEmpty ? loop.first : prefix[min(index, max(prefix.count - 1, 0))]
    }

    var isFinishRequested: Bool { finishRequested }
    var isFinishing: Bool { finishing }

    mutating func requestFinish() {
        finishRequested = true
        if looping, loop.isEmpty { enterSuffix() }
    }

    /// Drop a leftover timed-loop finish so the same pose can keep looping without replaying intro.
    mutating func cancelFinishAndResumeLoop() {
        finishRequested = false
        guard finishing || isFinished else { return }
        finishing = false
        isFinished = false
        looping = !loop.isEmpty
        index = 0
    }

    mutating func advance() -> Int? {
        if isFinished { return current }
        if finishing { return advanceSuffix() }
        if !looping {
            index += 1
            if index < prefix.count { return prefix[index] }
            looping = true
            index = 0
            if loop.isEmpty { return enterSuffix() }
            return loop[0]
        }
        let nextIndex = index + 1
        if nextIndex >= loop.count {
            if shouldFinishAfterCycle { return enterSuffix() }
            index = 0
            return loop[0]
        }
        index = nextIndex
        return loop[index]
    }

    private var shouldFinishAfterCycle: Bool {
        guard !suffix.isEmpty else { return false }
        switch mode {
        case .forever: return false
        case .once: return true
        case .untilTold: return finishRequested
        }
    }

    @discardableResult
    private mutating func enterSuffix() -> Int? {
        looping = false
        if suffix.isEmpty {
            finishing = false
            isFinished = true
            return current
        }
        finishing = true
        index = 0
        isFinished = suffix.count == 1
        return suffix[0]
    }

    private mutating func advanceSuffix() -> Int? {
        if index + 1 >= suffix.count {
            isFinished = true
            return suffix.last
        }
        index += 1
        if index == suffix.count - 1 { isFinished = true }
        return suffix[index]
    }
}

struct PetPack {
    let name: String
    let id: String
    let license: String?
    let atlas: CGImage?
    let columns: Int
    let rows: Int
    /// Normalized frame coordinate, measured from the top left.
    let anchor: CGPoint
    let flipHorizontal: Bool
    let clips: [PetAction: PetClip]
    let standardClips: [PetStandardAction: PetClip]
    /// Individual PNGs addressed by `frame(_:)`. Empty for atlas packs.
    let looseFrames: [CGImage]
    /// Petdex sheets encode left and right runs as separate rows. Loose-frame
    /// packs keep `walk_left` on `.walk` and flip it; their run clips stay unused by walking.
    let usesSpriteDirections: Bool
    /// Every state named in a loose-frame `pet.json`, including ones with no button yet.
    let stateClips: [String: PetClip]

    var frameWidth: Int {
        if let frame = looseFrames.first { return frame.width }
        guard let atlas, columns > 0 else { return 0 }
        return atlas.width / columns
    }

    var frameHeight: Int {
        if let frame = looseFrames.first { return frame.height }
        guard let atlas, rows > 0 else { return 0 }
        return atlas.height / rows
    }

    func frame(_ index: Int) -> CGImage? {
        if !looseFrames.isEmpty {
            guard looseFrames.indices.contains(index) else { return nil }
            return looseFrames[index]
        }
        guard let atlas, (0..<(columns * rows)).contains(index) else { return nil }
        return atlas.cropping(to: CGRect(
            x: (index % columns) * frameWidth, y: (index / columns) * frameHeight,
            width: frameWidth, height: frameHeight
        ))
    }

    func clip(_ action: PetAction, facingRight: Bool, reaction: PetStandardAction? = nil,
              stateName: String? = nil) -> (clip: PetClip, flipped: Bool) {
        if let stateName, let clip = stateClips[stateName] ?? stateClips[fallbackPose(stateName)] {
            return (clip, false)
        }
        if let reaction, let clip = standardClips[reaction] {
            return (clip, false)
        }
        if usesSpriteDirections, action == .walk, !standardClips.isEmpty {
            let direction: PetStandardAction = facingRight ? .runningRight : .runningLeft
            let opposite: PetStandardAction = facingRight ? .runningLeft : .runningRight
            if let clip = standardClips[direction] { return (clip, false) }
            if let clip = standardClips[opposite] { return (clip, true) }
        }
        // Native walk and peek art faces left. Flip only for directional actions.
        let directional = action == .walk || action == .sidePeek
        return (clips[action] ?? clips[.idle] ?? PetClip(loop: []),
                (directional && facingRight && flipHorizontal))
    }

    private func fallbackPose(_ name: String) -> String {
        switch name {
        case "play_phone", "failed", "eat": "waiting"
        default: name
        }
    }
}

enum PetPackLoader {
    static let maximumDimension = 4096
    static let maximumFrames = 128
    static let maximumSequenceFrames = 1_024
    private static let maximumFramesPerState = 64
    private static let maximumSequencePixels = 64_000_000
    /// 64M pixels at 8-bit RGBA. 16-bit RGBA is 8 bytes/pixel and must still fit this cap.
    private static let maximumSequenceBytes = 64_000_000 * 4
    private static let maximumImageBytes = 24 * 1024 * 1024
    private static let maximumManifestBytes = 64 * 1024

    enum Error: LocalizedError, Equatable {
        case missing(String), unsafePath(String), tooLarge(String)
        case invalidManifest(String), invalidImage(String), invalidGrid, missingIdle
        case invalidFrames(String), invalidFallback(String)

        var errorDescription: String? {
            switch self {
            case .missing(let item): "宠物包缺少或无法读取「\(item)」。"
            case .unsafePath(let item): "宠物包包含不安全的文件路径「\(item)」。"
            case .tooLarge(let item): "宠物包文件或图像超过大小限制「\(item)」。"
            case .invalidManifest(let reason): "宠物包声明无效：\(reason)。"
            case .invalidImage(let item): "无法解码单帧 PNG 或 WebP 精灵图「\(item)」。"
            case .invalidGrid: "精灵图网格无效或超过 \(PetPackLoader.maximumFrames) 帧。"
            case .missingIdle: "宠物包必须包含至少一张可用的待机帧。"
            case .invalidFrames(let action): "动作「\(action)」的帧索引或总数无效。"
            case .invalidFallback(let action): "动作「\(action)」的回退无效或形成循环。"
            }
        }
    }

    private struct Native: Decodable {
        struct Grid: Decodable { let columns: Int; let rows: Int }
        struct Anchor: Decodable { let x: Double; let y: Double }
        struct Animation: Decodable { let start: [Int]?; let loop: [Int]; let end: [Int]? }
        let schemaVersion: Int
        let id: String
        let displayName: String
        let license: String
        let spritesheetPath: String
        let grid: Grid
        let anchor: Anchor
        let flipHorizontal: Bool?
        let animations: [String: Animation]
        let fallbacks: [String: String]
    }

    private struct Standard: Decodable {
        let id: String?
        let slug: String?
        let displayName: String?
        let name: String?
        let spritesheetPath: String?
        let spriteVersionNumber: Int?
    }

    private struct LooseDocument: Decodable {
        struct State: Decodable {
            let dir: String
            let frames: Int
            let fps: Int
            let loop: Bool?
            /// 1-based inclusive gait range. Frames before this are intro, after are outro.
            let loopStart: Int?
            let loopEnd: Int?
        }
        let id: String?
        let slug: String?
        let displayName: String?
        let name: String?
        let frameSize: [Int]?
        let baselineRatio: Double?
        let states: [String: State]?
    }

    static func bundledDirectory(in bundle: Bundle = .main) -> URL? {
        bundle.resourceURL?.appendingPathComponent("Skins/DefaultBocchi")
    }

    static func bundled(in bundle: Bundle = .main) throws -> PetPack {
        guard let root = bundle.resourceURL?.appendingPathComponent("Skins/DefaultBocchi") else {
            throw Error.missing("DefaultBocchi")
        }
        return try load(directory: root)
    }

    static func load(directory: URL) throws -> PetPack {
        guard directory.isFileURL else { throw Error.unsafePath(directory.absoluteString) }
        let root = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard root >= 0 else { throw Error.missing(directory.lastPathComponent) }
        defer { close(root) }

        if let data = try read("manifest.json", root: root, limit: maximumManifestBytes, optional: true) {
            return try loadNative(decode(Native.self, from: data, file: "manifest.json"), root: root)
        }
        guard let data = try read("pet.json", root: root, limit: maximumManifestBytes) else {
            throw Error.missing("pet.json")
        }
        let document = try decode(LooseDocument.self, from: data, file: "pet.json")
        if document.states != nil {
            return try loadLoose(document, root: root)
        }
        return try loadStandard(decode(Standard.self, from: data, file: "pet.json"), root: root)
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data, file: String) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw Error.invalidManifest(file) }
    }

    private static func loadNative(_ manifest: Native, root: Int32) throws -> PetPack {
        guard manifest.schemaVersion == 1, let id = label(manifest.id),
              let name = label(manifest.displayName), let license = label(manifest.license),
              (0...1).contains(manifest.anchor.x), (0...1).contains(manifest.anchor.y) else {
            throw Error.invalidManifest("schemaVersion、名称、许可或基线")
        }
        let columns = manifest.grid.columns
        let rows = manifest.grid.rows
        guard columns > 0, rows > 0, columns <= maximumFrames / rows else { throw Error.invalidGrid }
        let frameCount = columns * rows
        var clips: [PetAction: PetClip] = [:]
        var totalFrames = 0
        for (name, animation) in manifest.animations {
            guard let action = PetAction(rawValue: name) else { throw Error.invalidFrames(name) }
            let clip = PetClip(start: animation.start ?? [], loop: animation.loop, end: animation.end ?? [])
            let frames = clip.start + clip.loop + clip.end
            totalFrames += frames.count
            guard !clip.loop.isEmpty, totalFrames <= maximumFrames,
                  frames.allSatisfy({ (0..<frameCount).contains($0) }) else { throw Error.invalidFrames(name) }
            clips[action] = clip
        }
        guard clips[.idle] != nil else { throw Error.missingIdle }
        var fallbacks: [PetAction: PetAction] = [:]
        for (key, value) in manifest.fallbacks {
            guard let from = PetAction(rawValue: key), let to = PetAction(rawValue: value) else {
                throw Error.invalidFallback(key)
            }
            fallbacks[from] = to
        }
        let declared = clips
        for action in PetAction.allCases {
            var target = action
            var visited: Set<PetAction> = [action]
            var resolved = declared[action]
            while let next = fallbacks[target] {
                guard visited.insert(next).inserted else { throw Error.invalidFallback(action.rawValue) }
                target = next
                resolved = resolved ?? declared[target]
            }
            clips[action] = resolved ?? declared[.idle]
        }
        guard let atlas = try image(manifest.spritesheetPath, root: root) else {
            throw Error.missing(manifest.spritesheetPath)
        }
        guard atlas.width.isMultiple(of: columns), atlas.height.isMultiple(of: rows) else {
            throw Error.invalidGrid
        }
        let pack = PetPack(name: name, id: id, license: license, atlas: atlas, columns: columns, rows: rows,
                           anchor: CGPoint(x: manifest.anchor.x, y: manifest.anchor.y),
                           flipHorizontal: manifest.flipHorizontal ?? false, clips: clips, standardClips: [:],
                           looseFrames: [], usesSpriteDirections: false, stateClips: [:])
        let idleFrames = declared[.idle]?.loop ?? []
        guard idleFrames.contains(where: { pack.frame($0).map(hasVisiblePixels) == true }) else {
            throw Error.missingIdle
        }
        return pack
    }

    private static func loadStandard(_ manifest: Standard, root: Int32) throws -> PetPack {
        guard let id = label(manifest.id) ?? label(manifest.slug),
              let name = label(manifest.displayName) ?? label(manifest.name) ?? label(id) else {
            throw Error.invalidManifest("pet.json 缺少 id 或 slug")
        }
        let atlas: CGImage
        if let path = manifest.spritesheetPath {
            guard let declared = try image(path, root: root) else { throw Error.missing(path) }
            atlas = declared
        } else {
            guard let discovered = try image("spritesheet.webp", root: root, optional: true)
                ?? image("spritesheet.png", root: root, optional: true) else {
                throw Error.missing("spritesheet.webp / spritesheet.png")
            }
            atlas = discovered
        }

        // Prefer canonical 192×208 cells. Also accept proportionally scaled atlases.
        let rows: Int
        switch (manifest.spriteVersionNumber, atlas.height) {
        case (nil, 1872), (1, _): rows = 9
        case (nil, 2288), (2, _): rows = 11
        case (nil, _):
            let candidates = [9, 11].filter { atlas.height.isMultiple(of: $0) }
            guard candidates.count == 1 else { throw Error.invalidGrid }
            rows = candidates[0]
        default: throw Error.invalidManifest("spriteVersionNumber")
        }
        guard atlas.width.isMultiple(of: 8), atlas.height.isMultiple(of: rows) else {
            throw Error.invalidGrid
        }
        let width = atlas.width / 8
        let height = atlas.height / rows
        // The standard reserves unused trailing cells, including the V2 neutral pose.
        let usedColumns = [6, 8, 8, 4, 5, 8, 6, 6, 6]
        var standard: [PetStandardAction: PetClip] = [:]
        for (row, action) in PetStandardAction.allCases.enumerated() {
            let populated = (0..<usedColumns[row]).compactMap { column -> Int? in
                let rect = CGRect(x: column * width, y: row * height, width: width, height: height)
                guard let frame = atlas.cropping(to: rect), hasVisiblePixels(frame) else { return nil }
                return row * 8 + column
            }
            if !populated.isEmpty { standard[action] = PetClip(loop: populated) }
        }
        guard let idle = standard[.idle] else { throw Error.missingIdle }
        let clips: [PetAction: PetClip] = [
            .idle: idle, .walk: standard[.runningLeft] ?? standard[.runningRight] ?? idle,
            .work: standard[.running] ?? standard[.review] ?? idle,
            .media: standard[.waiting] ?? standard[.review] ?? idle,
            .talk: standard[.waving] ?? standard[.waiting] ?? idle,
            .drag: standard[.jumping] ?? standard[.failed] ?? idle,
            .sidePeek: standard[.review] ?? standard[.waiting] ?? idle
        ]
        return PetPack(name: name, id: id, license: nil, atlas: atlas, columns: 8, rows: rows,
                       anchor: CGPoint(x: 0.5, y: 1), flipHorizontal: false, clips: clips,
                       standardClips: standard, looseFrames: [], usesSpriteDirections: true, stateClips: [:])
    }

    /// `pet.json` with a `states` map: each state is `01.png`…`NN.png` in its own folder.
    /// This does not build an atlas, so the 128-frame sheet cap does not apply.
    private static func loadLoose(_ manifest: LooseDocument, root: Int32) throws -> PetPack {
        guard let id = label(manifest.id) ?? label(manifest.slug),
              let name = label(manifest.displayName) ?? label(manifest.name) ?? label(id),
              let states = manifest.states else {
            throw Error.invalidManifest("pet.json 缺少 id 或 states")
        }
        let expectedSize = try frameSize(manifest.frameSize)
        let baseline = manifest.baselineRatio ?? 1
        guard (0...1).contains(baseline) else { throw Error.invalidManifest("baselineRatio") }

        guard states["idle"] != nil else { throw Error.missingIdle }
        var declaredFrames = 0
        for stateName in states.keys.sorted() {
            guard stateName.range(of: "^[a-z0-9_-]{1,64}$", options: .regularExpression) != nil,
                  let state = states[stateName],
                  (1...maximumFramesPerState).contains(state.frames), (1...60).contains(state.fps) else {
                throw Error.invalidFrames(stateName)
            }
            declaredFrames += state.frames
            guard declaredFrames <= maximumSequenceFrames else { throw Error.tooLarge(stateName) }
            if let expectedSize {
                let estimated = declaredFrames * expectedSize.width * expectedSize.height
                guard estimated <= maximumSequencePixels else { throw Error.tooLarge(stateName) }
            }
        }
        var loose: [CGImage] = []
        var decodedPixels = 0
        var decodedBytes = 0
        var stateClips: [String: PetClip] = [:]
        for stateName in states.keys.sorted() {
            let state = states[stateName]!
            let digits = max(2, String(state.frames).count)
            var indices: [Int] = []
            for number in 1...state.frames {
                let relative = "\(state.dir)/" + String(format: "%0*d.png", digits, number)
                guard let inspected = try inspectImage(relative, root: root) else { throw Error.missing(relative) }
                if let expectedSize, inspected.width != expectedSize.width || inspected.height != expectedSize.height {
                    throw Error.invalidFrames(stateName)
                }
                if let first = loose.first, inspected.width != first.width || inspected.height != first.height {
                    throw Error.invalidFrames(stateName)
                }
                let pixels = inspected.width * inspected.height
                let bytesPerPixel = inspected.bytesPerPixel
                guard pixels >= 0, bytesPerPixel > 0,
                      pixels <= Int.max / bytesPerPixel,
                      decodedPixels <= maximumSequencePixels - pixels else {
                    throw Error.tooLarge(stateName)
                }
                let bytes = pixels * bytesPerPixel
                guard decodedBytes <= maximumSequenceBytes - bytes else {
                    throw Error.tooLarge(stateName)
                }
                let decoded = try decodeImage(inspected, path: relative)
                decodedPixels += pixels
                decodedBytes += bytes
                indices.append(loose.count)
                loose.append(decoded)
            }
            let interval = Duration.milliseconds(1000 / state.fps)
            let table = BocchiLoopTable.range(packID: id, state: stateName)
            let clip = try splitLooseClip(indices, loop: state.loop,
                                          loopStart: table?.start ?? state.loopStart,
                                          loopEnd: table?.end ?? state.loopEnd,
                                          interval: interval, name: stateName)
            stateClips[stateName] = clip
        }
        guard let idle = stateClips["idle"] else { throw Error.missingIdle }
        let idleFrames = idle.start + idle.loop + idle.end
        guard idleFrames.contains(where: { hasVisiblePixels(loose[$0]) }) else { throw Error.missingIdle }

        let clips: [PetAction: PetClip] = [
            .idle: idle,
            .walk: stateClips["walk_left"] ?? idle,
            .work: stateClips["review"] ?? stateClips["running"] ?? idle,
            .media: stateClips["watch_tv"] ?? stateClips["waiting"] ?? idle,
            .talk: stateClips["waving"] ?? stateClips["waiting"] ?? idle,
            .drag: stateClips["drag"] ?? stateClips["jumping"] ?? stateClips["failed"] ?? idle,
            .sidePeek: stateClips["waiting"] ?? idle
        ]
        let standardNames: [(String, PetStandardAction)] = [
            ("idle", .idle), ("run_right", .runningRight), ("run_left", .runningLeft),
            ("waving", .waving), ("jumping", .jumping), ("failed", .failed),
            ("waiting", .waiting), ("running", .running), ("review", .review)
        ]
        var standard: [PetStandardAction: PetClip] = [:]
        for (stateName, action) in standardNames {
            if let clip = stateClips[stateName] { standard[action] = clip }
        }
        return PetPack(name: name, id: id, license: nil, atlas: nil, columns: 1, rows: 1,
                       anchor: CGPoint(x: 0.5, y: baseline),
                       flipHorizontal: stateClips["walk_left"] != nil, clips: clips,
                       standardClips: standard, looseFrames: loose, usesSpriteDirections: false,
                       stateClips: stateClips)
    }

    private static func frameSize(_ values: [Int]?) throws -> (width: Int, height: Int)? {
        guard let values else { return nil }
        guard values.count == 2, values[0] > 0, values[1] > 0,
              values[0] <= maximumDimension, values[1] <= maximumDimension else {
            throw Error.invalidManifest("frameSize")
        }
        return (values[0], values[1])
    }

    private static func splitLooseClip(_ indices: [Int], loop: Bool?, loopStart: Int?, loopEnd: Int?,
                                       interval: Duration, name: String) throws -> PetClip {
        if let loopStart, let loopEnd {
            guard loopStart >= 1, loopEnd >= loopStart, loopEnd <= indices.count else {
                throw Error.invalidFrames(name)
            }
            let loopRange = (loopStart - 1)..<loopEnd
            return PetClip(start: Array(indices[..<loopRange.lowerBound]),
                           loop: Array(indices[loopRange]),
                           end: Array(indices[loopRange.upperBound...]),
                           frameDuration: interval)
        }
        if loopStart != nil || loopEnd != nil { throw Error.invalidFrames(name) }
        if loop ?? true {
            return PetClip(loop: indices, frameDuration: interval)
        }
        return PetClip(start: Array(indices.dropLast()), loop: Array(indices.suffix(1)),
                       frameDuration: interval)
    }

    private static func label(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty, trimmed.count <= 120 else { return nil }
        return trimmed
    }

    private static func hasVisiblePixels(_ image: CGImage) -> Bool {
        let layout = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: layout),
              let data = context.data else { return false }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.clear(bounds)
        context.draw(image, in: bounds)
        let bytes = UnsafeRawBufferPointer(start: data, count: context.bytesPerRow * image.height)
        for row in 0..<image.height {
            let offset = row * context.bytesPerRow
            for column in 0..<image.width where bytes[offset + column * 4 + 3] != 0 {
                return true
            }
        }
        return false
    }

    private struct InspectedImage {
        let source: CGImageSource
        let width: Int
        let height: Int
        let bytesPerPixel: Int
    }

    static func decodedBytesPerPixel(depth: Int, bitsPerPixel: Int?) -> Int {
        let fromBits = bitsPerPixel.map { max(4, ($0 + 7) / 8) } ?? 4
        return depth > 8 ? max(fromBits, 8) : fromBits
    }

    private static func inspectImage(_ path: String, root: Int32, optional: Bool = false) throws -> InspectedImage? {
        guard let data = try read(path, root: root, limit: maximumImageBytes, optional: optional) else {
            return nil
        }
        let ext = (path as NSString).pathExtension.lowercased()
        let expected = ext == "png" ? UTType.png.identifier : ext == "webp" ? "org.webmproject.webp" : nil
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let expected, let source = CGImageSourceCreateWithData(data as CFData, options),
              CGImageSourceGetType(source) as String? == expected, CGImageSourceGetCount(source) == 1,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else {
            throw Error.invalidImage(path)
        }
        guard width <= maximumDimension, height <= maximumDimension else { throw Error.tooLarge(path) }
        let depth = (info[kCGImagePropertyDepth] as? Int) ?? 8
        return InspectedImage(source: source, width: width, height: height,
                              bytesPerPixel: decodedBytesPerPixel(depth: depth, bitsPerPixel: depth * 4))
    }

    private static func decodeImage(_ inspected: InspectedImage, path: String) throws -> CGImage {
        let decodeOptions = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let atlas = CGImageSourceCreateImageAtIndex(inspected.source, 0, decodeOptions),
              atlas.width == inspected.width, atlas.height == inspected.height,
              CGImageSourceGetStatusAtIndex(inspected.source, 0) == .statusComplete else {
            throw Error.invalidImage(path)
        }
        return atlas
    }

    private static func image(_ path: String, root: Int32, optional: Bool = false) throws -> CGImage? {
        guard let inspected = try inspectImage(path, root: root, optional: optional) else { return nil }
        return try decodeImage(inspected, path: path)
    }

    /// Open relative to an already-open directory. O_NOFOLLOW applies to every component,
    /// so a path cannot escape even if a component is replaced while we read the pack.
    static func readBounded(_ path: String, root: Int32, limit: Int) throws -> Data? {
        try read(path, root: root, limit: limit, optional: true)
    }

    private static func read(_ path: String, root: Int32, limit: Int, optional: Bool = false) throws -> Data? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.utf8.count <= 1024, !path.contains("\\"), !path.contains("\0"), !path.contains(":"),
              !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw Error.unsafePath(path)
        }
        var parent = root
        defer { if parent != root { close(parent) } }
        for part in parts.dropLast() {
            let next = openat(parent, String(part), O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
            guard next >= 0 else { throw Error.unsafePath(path) }
            if parent != root { close(parent) }
            parent = next
        }
        let fd = openat(parent, String(parts[parts.count - 1]), O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ELOOP { throw Error.unsafePath(path) }
            if optional && errno == ENOENT { return nil }
            throw Error.missing(path)
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var statInfo = stat()
        guard fstat(fd, &statInfo) == 0, statInfo.st_mode & S_IFMT == S_IFREG else {
            throw Error.unsafePath(path)
        }
        guard statInfo.st_size <= limit else { throw Error.tooLarge(path) }
        let data: Data
        do { data = try file.read(upToCount: limit + 1) ?? Data() }
        catch { throw Error.missing(path) }
        guard data.count <= limit else { throw Error.tooLarge(path) }
        return data
    }
}
