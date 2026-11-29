import Foundation

/// 本地意图路由。不调用模型。
/// 闲聊不挂工具；只有触发词或用户点选的工具才会带上对应定义。
struct IntentRouter: IntentRouterProtocol {
    func route(_ input: String, selectedTool: ToolName?) -> IntentRoutingResult {
        let memory = Self.explicitMemory(in: input)
        if let selectedTool {
            return IntentRoutingResult(route: .tools([selectedTool]), explicitMemoryTrigger: memory)
        }
        let tools = Self.tools(in: input)
        let route: IntentRoute = tools.isEmpty ? .conversation : .tools(tools)
        return IntentRoutingResult(route: route, explicitMemoryTrigger: memory)
    }

    private static let memoryCues = [
        "帮我记住", "请记住", "记住",
        "帮我记一下", "帮我记",
        "我决定", "我打算",
        "以后都要", "以后都",
    ]

    private static let organizePhrases = [
        "整理桌面", "收拾桌面", "清理桌面", "归类桌面", "桌面整理", "撤销整理", "撤销桌面",
    ]
    private static let notePhrases = ["帮我记", "记一下", "记笔记", "写笔记", "记录一下"]
    private static let windowPhrases = [
        "左半屏", "右半屏", "分屏", "恢复窗口", "恢复原布局", "最大化窗口", "窗口最大化", "并排窗口",
    ]

    private static func tools(in input: String) -> Set<ToolName> {
        var names = Set<ToolName>()
        if organizePhrases.contains(where: { input.contains($0) }) {
            names.insert(.organizeDesktop)
        }
        if notePhrases.contains(where: { input.contains($0) }) {
            names.insert(.saveNote)
        }
        if windowPhrases.contains(where: { input.contains($0) }) {
            names.insert(.arrangeWindows)
        }
        if input.contains("撤销") {
            if input.contains("窗口") || input.contains("分屏") {
                names.insert(.arrangeWindows)
            } else if input.contains("桌面") || input.contains("整理") || isBareUndo(input) {
                names.insert(.organizeDesktop)
            }
        }
        return names
    }

    private static func isBareUndo(_ input: String) -> Bool {
        let trimmed = input
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "。！？!?"))
        return trimmed == "撤销" || trimmed == "撤销一下"
    }

    /// 抽出触发词后面的内容。没有可保存的正文时返回 nil。
    static func explicitMemory(in input: String) -> String? {
        var best: (range: Range<String.Index>, length: Int)?
        for cue in memoryCues {
            guard let range = input.range(of: cue) else { continue }
            if let current = best {
                if range.lowerBound > current.range.lowerBound { continue }
                if range.lowerBound == current.range.lowerBound && cue.count <= current.length { continue }
            }
            best = (range, cue.count)
        }
        guard let best else { return nil }
        var rest = String(input[best.range.upperBound...])
        let punctuation = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "：:，,。.!！？?"))
        rest = rest.trimmingCharacters(in: punctuation)
        guard !rest.isEmpty else { return nil }
        return rest
    }
}
