import Foundation

struct QuickPromptItem: Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let instruction: String
}

enum QuickPromptGenerator {
    static func defaultPrompts(for rawText: String) -> [QuickPromptItem] {
        [
            QuickPromptItem(
                id: "translate",
                title: "翻译",
                instruction: "请将以下内容准确、自然地翻译成简体中文（如果原文主要是中文，则翻译为自然地道的英文）。只输出译文，不要添加多余开场白。"
            ),
            QuickPromptItem(
                id: "explain",
                title: "解释",
                instruction: "请用通俗易懂的大白话解释这段内容或概念是什么意思，讲清核心含义，避免堆砌生僻术语。"
            ),
            QuickPromptItem(
                id: "expand",
                title: "扩展",
                instruction: "请围绕这段内容做有启发性的延伸扩展：从背后原理、生活例子、常见误区或相关联的概念中，挑出最有价值的 2 到 3 点简洁展开。"
            ),
        ]
    }

    static func makeAnswerRequest(selectedText: String, userQuestion: String) -> LLMRequest {
        let system = """
        你是 Pinker，一个聪明、清晰、直接的桌面阅读助手。
        用户划选了一段内容并向你提问。请直接围绕划选内容回答，语言自然通顺、重点清晰、避免废话和套话。
        """
        let user = """
        【划选内容】
        \(selectedText)

        【用户问题】
        \(userQuestion)
        """
        return LLMRequest(
            messages: [
                .system(system),
                .user(user),
            ],
            tools: []
        )
    }
}
