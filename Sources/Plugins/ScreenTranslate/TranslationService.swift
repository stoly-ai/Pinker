import Foundation

enum TranslationDirection: String, Codable, Sendable {
    case englishToChinese = "en_to_zh"
}

enum TranslationPromptBuilder {
    static let englishToChineseSystemPrompt = """
    你是一位专业、准确的英译中翻译器。
    请将用户提供的英文文本翻译为自然、准确、通顺的简体中文。
    要求：
    1. 只输出中文译文，不要添加任何开场白、解释、注释、引号或角色扮演口吻。
    2. 保留专有名词、代码标识符、命令行参数、URL 和数字格式。
    3. 保持原文的段落与列表结构。
    4. 若输入中夹杂少量中文，保留其含义并与译文自然衔接。
    """

    static func makeRequest(sourceText: String, direction: TranslationDirection = .englishToChinese) -> LLMRequest {
        switch direction {
        case .englishToChinese:
            return LLMRequest(
                messages: [
                    .system(englishToChineseSystemPrompt),
                    .user(sourceText),
                ],
                tools: []
            )
        }
    }
}

/// 将 OCR 文本通过宿主模型流式翻译为简体中文。
struct LLMTranslationService: Sendable {
    typealias StreamProvider = @Sendable (LLMRequest) -> AsyncThrowingStream<LLMOutputChunk, Error>

    func translateToChinese(
        _ sourceText: String,
        stream: @escaping StreamProvider
    ) -> AsyncThrowingStream<String, Error> {
        let request = TranslationPromptBuilder.makeRequest(sourceText: sourceText, direction: .englishToChinese)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await chunk in stream(request) {
                        if Task.isCancelled { break }
                        if case .text(let fragment) = chunk, !fragment.isEmpty {
                            continuation.yield(fragment)
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}
