import Foundation

enum LLMMessage: Codable, Equatable, Sendable {
    case system(String)
    case user(String)
    case assistant(text: String, toolCalls: [LLMToolCall])
    case tool(callID: String, content: String)
}

struct LLMToolCall: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let argumentsJSON: String
}

struct LLMRequest: Sendable {
    let messages: [LLMMessage]
    let tools: [ToolDefinition]
}

enum LLMOutputChunk: Equatable, Sendable {
    case text(String)
    case reasoning(String)
    /// A complete tool call after all argument fragments have arrived.
    case toolCall(LLMToolCall)
}

protocol LLMClientProtocol: Sendable {
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMOutputChunk, Error>
}

enum IntentRoute: Equatable, Sendable {
    case conversation
    case tools(Set<ToolName>)
}

struct IntentRoutingResult: Equatable, Sendable {
    let route: IntentRoute
    let explicitMemoryText: String?
}

protocol IntentRouterProtocol: Sendable {
    func route(_ input: String, selectedTool: ToolName?) -> IntentRoutingResult
}
