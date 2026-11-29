import Foundation
import NaturalLanguage

/// 双列中文分词。
///
/// `tokenized_nl` 走系统 `NLTokenizer(.word)`，二字新词经常被拆开。
/// `tokenized_bigram` 对连续汉字做相邻二元切分，用来兜住「桌宠」「分屏」这类词。
/// 查询词一律加引号后再交给 FTS5，避免 `-`、`*`、`OR` 这类语法被当成运算符。
enum ChineseTokenizer {
    static let version = "nl-word+cjk-bigram-v1"

    struct Columns: Equatable, Sendable {
        var naturalLanguage: [String]
        var bigrams: [String]

        var naturalLanguageText: String { naturalLanguage.joined(separator: " ") }
        var bigramText: String { bigrams.joined(separator: " ") }
    }

    enum ColumnScope: Sendable {
        case dual
        case naturalLanguageOnly
        case bigramOnly
    }

    static func columns(for text: String) -> Columns {
        let folded = fold(text)
        return Columns(
            naturalLanguage: naturalLanguageTokens(in: folded),
            bigrams: bigramTokens(in: folded)
        )
    }

    /// 两列用 OR 合并。每一列内部的词用 AND，避免单个汉字把无关文档全部召回。
    /// 默认检索同时查 `tags`。单列对照测试不查标签，避免把基线测成另一件事。
    static func matchExpression(for query: String, scope: ColumnScope = .dual) -> String? {
        let columns = columns(for: query)
        var parts: [String] = []
        if scope != .bigramOnly, let clause = clause(column: "tokenized_nl", tokens: columns.naturalLanguage) {
            parts.append(clause)
        }
        if scope != .naturalLanguageOnly, let clause = clause(column: "tokenized_bigram", tokens: columns.bigrams) {
            parts.append(clause)
        }
        if scope == .dual, let clause = clause(column: "tags", tokens: columns.naturalLanguage) {
            parts.append(clause)
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " OR ")
    }

    static func literal(_ token: String) -> String {
        "\"" + token.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// 过长的 MATCH 会让 FTS5 直接报错。每列最多 16 个词，拼出来的正文也不超过 360 个字符。
    private static let maxTokensPerClause = 16
    private static let maxClauseCharacters = 360

    private static func clause(column: String, tokens: [String]) -> String? {
        var unique = Array(uniqueTokens(tokens).prefix(maxTokensPerClause))
        guard !unique.isEmpty else { return nil }
        while unique.count > 1 && clauseBody(unique).count > maxClauseCharacters {
            unique.removeLast()
        }
        let body = clauseBody(unique)
        guard body.count <= maxClauseCharacters else { return nil }
        return "\(column) : (\(body))"
    }

    private static func clauseBody(_ tokens: [String]) -> String {
        tokens.map(literal).joined(separator: " AND ")
    }

    private static func uniqueTokens(_ tokens: [String]) -> [String] {
        var seen = Set<String>()
        return tokens.filter { seen.insert($0).inserted }
    }

    private static func fold(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
    }

    private static func naturalLanguageTokens(in text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var tokens: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            tokens.append(contentsOf: scriptRuns(in: String(text[range])))
            return true
        }
        return tokens
    }

    /// 连续汉字：两字及以上只保留相邻二元；单独一个字保留本身。英文和数字整段保留并转成小写。
    private static func bigramTokens(in text: String) -> [String] {
        var tokens: [String] = []
        var han: [Character] = []
        var latin = ""

        func flushHan() {
            if han.count == 1 {
                tokens.append(String(han[0]))
            } else if han.count >= 2 {
                for index in 0..<(han.count - 1) {
                    tokens.append(String(han[index]) + String(han[index + 1]))
                }
            }
            han.removeAll(keepingCapacity: true)
        }

        func flushLatin() {
            if !latin.isEmpty {
                tokens.append(latin.lowercased())
                latin = ""
            }
        }

        for character in text {
            switch kind(of: character) {
            case .han:
                flushLatin()
                han.append(character)
            case .latin:
                flushHan()
                latin.append(character)
            case .other:
                flushHan()
                flushLatin()
            }
        }
        flushHan()
        flushLatin()
        return tokens
    }

    private static func scriptRuns(in token: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var currentKind: ScriptKind?

        func flush() {
            if let kind = currentKind, !current.isEmpty {
                let piece = kind == .latin ? current.lowercased() : current
                if !piece.isEmpty {
                    tokens.append(piece)
                }
            }
            current = ""
            currentKind = nil
        }

        for character in token {
            let script = kind(of: character)
            if script == .other {
                flush()
                continue
            }
            if let currentKind, currentKind != script {
                flush()
            }
            currentKind = script
            current.append(character)
        }
        flush()
        return tokens
    }

    private enum ScriptKind {
        case han
        case latin
        case other
    }

    private static func kind(of character: Character) -> ScriptKind {
        if character.isASCII, character.isLetter || character.isNumber {
            return .latin
        }
        for scalar in character.unicodeScalars where scalar.properties.isIdeographic {
            return .han
        }
        return .other
    }
}
