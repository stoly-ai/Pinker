import Foundation

struct MemoryCaptureNotice: Equatable, Sendable {
    enum Kind: String, Sendable {
        case todo, completedTodo, reviewCard, masteredTopic, aboutMe
    }

    let id: String
    let kind: Kind
    let summary: String
}

/// Holds only a possible opening delimiter, or the bounded payload of a hidden comment.
struct MemoryCaptureFilter {
    private static let opening = Data("<!--PET_MEMORY:".utf8)
    private static let closing = Data("-->".utf8)
    private static let maximumPayload = 32 * 1024
    private var waiting = Data()
    private var payload: Data? = nil
    private var recoveryOffset: Int?
    private var oversized = false
    private var inString = false
    private var escaped = false
    private(set) var captured: Data?

    mutating func consume(_ text: String) -> String {
        waiting.append(contentsOf: text.utf8)
        var visible = Data()
        while !waiting.isEmpty {
            let delimiter = payload == nil ? Self.opening : Self.closing
            if let range = waiting.range(of: delimiter) {
                if payload == nil {
                    visible.append(contentsOf: waiting[..<range.lowerBound])
                    payload = Data()
                } else {
                    appendHidden(waiting[..<range.lowerBound])
                    if inString {
                        appendHidden(waiting[range])
                        // Keep the last ambiguous delimiter as a fallback. A later unquoted
                        // delimiter takes precedence, so valid JSON strings stay hidden.
                        if !oversized { recoveryOffset = payload?.count }
                    } else {
                        if !oversized, captured == nil { captured = payload }
                        resetMarker()
                    }
                }
                waiting = Data(waiting[range.upperBound...])
            } else {
                let retained = stride(from: min(delimiter.count - 1, waiting.count), through: 1, by: -1)
                    .first { waiting.suffix($0).elementsEqual(delimiter.prefix($0)) } ?? 0
                let end = waiting.count - retained
                if payload == nil {
                    visible.append(contentsOf: waiting.prefix(end))
                } else {
                    appendHidden(waiting.prefix(end))
                }
                waiting = Data(waiting.suffix(retained))
                break
            }
        }
        return String(decoding: visible, as: UTF8.self)
    }

    mutating func finish() -> String {
        var visible = ""
        while let offset = recoveryOffset, let payload, !oversized {
            var suffix = Data(payload.dropFirst(offset))
            suffix.append(waiting)
            waiting.removeAll()
            resetMarker()
            // Run the recovered suffix through the filter as it may contain another marker.
            visible += consume(String(decoding: suffix, as: UTF8.self))
        }
        defer { waiting.removeAll() }
        if payload == nil, !waiting.starts(with: Data("<!".utf8)) {
            visible += String(decoding: waiting, as: UTF8.self)
        }
        return visible
    }

    private mutating func resetMarker() {
        payload = nil
        recoveryOffset = nil
        oversized = false
        inString = false
        escaped = false
    }

    private mutating func appendHidden(_ bytes: Data) {
        for byte in bytes {
            if escaped {
                escaped = false
            } else if inString && byte == 0x5C {
                escaped = true
            } else if byte == 0x22 {
                inString.toggle()
            }
        }
        guard !oversized else { return }
        guard bytes.count <= Self.maximumPayload - (payload?.count ?? 0) else {
            oversized = true
            payload = Data()
            return
        }
        payload?.append(bytes)
    }
}

struct MemoryCapture {
    static let instruction = """
    正常回复后，可附且仅附一个隐藏标记 <!--PET_MEMORY:{"todos":[],"completedTodos":[],"reviewCards":[],"masteredTopics":[],"aboutNotes":[]}-->。
    只从本轮用户自己的话提取。没有可记的内容时省略标记，不在可见回复中输出标记或 JSON。
    todos 元素为 {"title":"具体待办","dueISO8601":"带时区的绝对时间"}，时间不明确就省略。仅捕捉用户确实要做的事，忽略假设、引用和他人安排。
    completedTodos 为已完成事项的原有标题字符串，masteredTopics 为用户明确表示早会了的知识主题字符串。无确定匹配就省略。
    reviewCards 元素为 {"topic":"具体主题","question":"复习题","answer":"简短答案"}。只有同一主题追问达到两轮、明确说懂了/原来如此/学到了，或跨轮重复询问同类概念时才收录。忽略天气、临时翻译、一次性报错、改文案。
    aboutNotes 元素为 {"text":"用户明确提出的回答风格偏好","category":"style"}。不要推测隐性偏好，不要记录密钥或密码。
    """

    let fields: [String: Any]

    init?(_ data: Data?) {
        guard let data, let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        self.fields = fields
    }

    func apply(
        to store: MarkdownMemoryStore, userText: String, context: [ConversationTurn],
        date: Date, generation: Int, notice: (@Sendable (MemoryCaptureNotice) -> Void)?
    ) async {
        for todo in objects("todos") {
            guard !Task.isCancelled, let title = todo["title"] as? String else { continue }
            let due = (todo["dueISO8601"] as? String).flatMap(Self.parseDate)
            if let entry = try? await store.captureTodo(
                title: title, dueAt: due, at: date, expectedClearGeneration: generation
            ) {
                notice?(MemoryCaptureNotice(id: entry.id, kind: .todo, summary: entry.title))
            }
        }
        if Self.signalsCompletion(userText) {
            for title in strings("completedTodos") where !Task.isCancelled {
                if let item = try? await store.markCompleted(matchingText: title, expectedClearGeneration: generation) {
                    notice?(MemoryCaptureNotice(id: item.id, kind: .completedTodo, summary: item.title))
                }
            }
        }
        if ["早会了", "早就会了", "已经会了", "已掌握", "很熟", "不用再考", "不用考"].contains(where: userText.contains),
           !["没掌握", "没有掌握", "不熟", "还不会"].contains(where: userText.contains) {
            for topic in strings("masteredTopics") where !Task.isCancelled {
                if let card = try? await store.markMastered(matchingTopic: topic, expectedClearGeneration: generation) {
                    notice?(MemoryCaptureNotice(id: card.id, kind: .masteredTopic, summary: card.topic))
                }
            }
        } else {
            for card in objects("reviewCards") {
                guard !Task.isCancelled,
                      let topic = card["topic"] as? String,
                      let question = card["question"] as? String,
                      let answer = card["answer"] as? String else { continue }
                let localSignal = Self.hasLearningSignal(topic: topic, userText: userText, context: context)
                if !localSignal {
                    guard Self.isStudyTopic(topic, userText: userText),
                          Self.isQuestion(userText), userText.localizedCaseInsensitiveContains(topic) else { continue }
                    let prior = (try? await store.priorUserMessages(matching: topic, before: date,
                                                                   expectedClearGeneration: generation)) ?? []
                    guard prior.contains(where: { Self.isQuestion($0) && $0.localizedCaseInsensitiveContains(topic) }) else {
                        continue
                    }
                }
                if let entry = try? await store.insertReviewCard(
                    topic: topic, question: question, answer: answer, at: date, expectedClearGeneration: generation
                ) {
                    notice?(MemoryCaptureNotice(id: entry.id, kind: .reviewCard, summary: entry.topic))
                }
            }
        }
        for item in objects("aboutNotes") {
            guard !Task.isCancelled, item["category"] as? String == "style", let text = item["text"] as? String else { continue }
            if let entry = try? await store.captureAboutStyle(text, at: date, expectedClearGeneration: generation) {
                notice?(MemoryCaptureNotice(id: entry.id, kind: .aboutMe, summary: entry.text))
            }
        }
    }

    private func objects(_ key: String) -> [[String: Any]] {
        ((fields[key] as? [Any]) ?? []).prefix(8).compactMap { $0 as? [String: Any] }
    }

    private func strings(_ key: String) -> [String] {
        ((fields[key] as? [Any]) ?? []).prefix(8).compactMap { $0 as? String }
    }

    private static func parseDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    private static func signalsCompletion(_ text: String) -> Bool {
        let signals = ["做完", "开完", "交完", "完成了", "已完成", "搞定", "买好了", "弄完", "办完", "写完", "发完", "结束了"]
        let clauses = text.split(whereSeparator: { "，。！？、,;；?!\n".contains($0) })
        return clauses.contains { clause in
            signals.contains(where: clause.contains) &&
                !["没", "还要", "如果", "以后", "等我", "做完后", "开完后", "交完后"].contains(where: clause.contains)
        }
    }

    static func isQuestion(_ text: String) -> Bool {
        ["?", "？", "什么", "为何", "为什么", "怎么", "请解释", "举例", "举个例", "区别", "原理", "再讲"].contains(where: text.contains)
    }

    private static func isStudyTopic(_ topic: String, userText: String) -> Bool {
        guard topic.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 else { return false }
        let opening = (topic + " " + userText).lowercased()
        let noise = ["天气", "临时翻译", "翻译一下", "翻译成", "报错码", "改文案", "天气预报", "汇率"]
        return !noise.contains(where: opening.contains) &&
            opening.range(of: #"\b(error|http)\s*[45]\d{2}\b"#, options: .regularExpression) == nil
    }

    static func hasLearningSignal(topic: String, userText: String, context: [ConversationTurn]) -> Bool {
        let topic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isStudyTopic(topic, userText: userText) else { return false }
        func refers(_ text: String) -> Bool { text.localizedCaseInsensitiveContains(topic) }
        if ["懂了", "原来如此", "学到了", "明白了", "理解了"].contains(where: userText.contains),
           !["没懂", "不懂", "没明白", "不明白"].contains(where: userText.contains) {
            return refers(userText) || context.last.map { refers($0.user.text) || refers($0.assistant.text) } == true
        }
        let earlierQuestion = context.contains { refers($0.user.text) && isQuestion($0.user.text) }
        if earlierQuestion && refers(userText) && isQuestion(userText) { return true }
        let followUp = ["为什么", "怎么", "举个例", "举例", "再讲", "再解释", "区别", "具体", "原理", "那如果", "？", "?"]
        guard followUp.contains(where: userText.contains),
              let last = context.last else { return false }
        return (refers(last.user.text) && isQuestion(last.user.text)) || (refers(last.assistant.text) && earlierQuestion)
    }
}
