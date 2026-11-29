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

struct LLMToolCallDelta: Equatable, Sendable {
    /// Zero-based position in the assistant's tool calls for this response.
    let index: Int
    let id: String?
    let nameFragment: String?
    let argumentsJSONFragment: String?
}

enum LLMOutputChunk: Equatable, Sendable {
    case text(String)
    case reasoning(String)
    case toolCallDelta(LLMToolCallDelta)
    /// The complete, executable tool call. Deltas are for progress only.
    case toolCall(LLMToolCall)
}

protocol LLMClientProtocol: Sendable {
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMOutputChunk, Error>
    /// Tests the current provider and model configuration.
    func testConnection() async throws
    /// Returns the local Ollama URL when found. An absent server returns nil.
    func detectLocalOllama() async throws -> URL?
}

enum IntentRoute: Equatable, Sendable {
    case conversation
    case tools(Set<ToolName>)
}

struct IntentRoutingResult: Equatable, Sendable {
    let route: IntentRoute
    /// Text to save locally, independently of which tools are enabled for the model.
    let explicitMemoryTrigger: String?
}

protocol IntentRouterProtocol: Sendable {
    func route(_ input: String, selectedTool: ToolName?) -> IntentRoutingResult
}
