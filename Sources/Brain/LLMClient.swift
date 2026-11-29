import Foundation

enum LLMProviderPreset: String, CaseIterable, Sendable, Equatable {
    case openAI
    case deepSeek
    case tongyiQianwen
    case siliconFlow
    case ollama

    var displayName: String {
        switch self {
        case .openAI: return "OpenAI"
        case .deepSeek: return "DeepSeek"
        case .tongyiQianwen: return "通义千问"
        case .siliconFlow: return "硅基流动"
        case .ollama: return "本地 Ollama"
        }
    }

    var baseURL: URL {
        switch self {
        case .openAI: return URL(string: "https://api.openai.com/v1")!
        case .deepSeek: return URL(string: "https://api.deepseek.com/v1")!
        case .tongyiQianwen: return URL(string: "https://dashscope.aliyuncs.com/compatible-mode/v1")!
        case .siliconFlow: return URL(string: "https://api.siliconflow.cn/v1")!
        case .ollama: return URL(string: "http://127.0.0.1:11434/v1")!
        }
    }

    var defaultModel: String {
        switch self {
        case .openAI: return "gpt-4o-mini"
        case .deepSeek: return "deepseek-chat"
        case .tongyiQianwen: return "qwen-plus"
        case .siliconFlow: return "deepseek-ai/DeepSeek-V3"
        case .ollama: return "llama3.2"
        }
    }

    var requiresAPIKey: Bool { self != .ollama }
}

struct LLMClientConfiguration: Sendable, Equatable, CustomStringConvertible {
    var baseURL: URL
    var model: String
    var apiKey: String?
    var requiresAPIKey: Bool

    init(preset: LLMProviderPreset, model: String? = nil, apiKey: String? = nil) {
        baseURL = preset.baseURL
        self.model = model ?? preset.defaultModel
        self.apiKey = apiKey
        requiresAPIKey = preset.requiresAPIKey
    }

    init(baseURL: URL, model: String, apiKey: String?, requiresAPIKey: Bool) {
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.requiresAPIKey = requiresAPIKey
    }

    var description: String {
        let key = (apiKey?.isEmpty == false) ? "[redacted]" : "nil"
        return "LLMClientConfiguration(baseURL: \(baseURL.absoluteString), model: \(model), requiresAPIKey: \(requiresAPIKey), apiKey: \(key))"
    }
}

enum LLMReachabilityFailure: Equatable, Sendable {
    case network
    case timedOut
    case appTransportSecurity
}

enum LLMClientError: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    case missingAPIKey
    case authenticationFailed
    case modelNotFound(String)
    case unreachable(LLMReachabilityFailure)
    case invalidResponse

    var description: String { errorDescription ?? "请求失败" }

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "缺少 API Key"
        case .authenticationFailed:
            return "鉴权失败"
        case .modelNotFound(let model):
            return "模型不存在：\(model)"
        case .unreachable(let failure):
            switch failure {
            case .network: return "本地网络不可达"
            case .timedOut: return "连接超时"
            case .appTransportSecurity: return "ATS 不允许这个地址"
            }
        case .invalidResponse:
            return "服务返回了无法识别的结果"
        }
    }
}

struct LLMTransportResponse: @unchecked Sendable {
    var statusCode: Int
    var body: AsyncThrowingStream<Data, Error>
}

struct LLMTransport: Sendable {
    var fetch: @Sendable (URLRequest) async throws -> LLMTransportResponse

    static func urlSession(_ session: URLSession = .shared) -> LLMTransport {
        LLMTransport { request in
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw LLMClientError.invalidResponse
            }
            let stream = AsyncThrowingStream<Data, Error> { continuation in
                let task = Task {
                    do {
                        for try await line in bytes.lines {
                            try Task.checkCancellation()
                            var data = Data(line.utf8)
                            data.append(0x0A)
                            continuation.yield(data)
                        }
                        continuation.finish()
                    } catch is CancellationError {
                        continuation.finish(throwing: CancellationError())
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { reason in
                    if case .cancelled = reason { task.cancel() }
                }
            }
            return LLMTransportResponse(statusCode: http.statusCode, body: stream)
        }
    }
}

struct LLMClient: LLMClientProtocol {
    var configuration: LLMClientConfiguration
    var transport: LLMTransport

    init(configuration: LLMClientConfiguration, transport: LLMTransport = .urlSession()) {
        self.configuration = configuration
        self.transport = transport
    }

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMOutputChunk, Error> {
        let configuration = configuration
        let transport = transport
        return AsyncThrowingStream { continuation in
            let task = Task.detached {
                do {
                    try Task.checkCancellation()
                    try Self.ensureKey(configuration)
                    let urlRequest = try Self.chatRequest(configuration, request: request)
                    let response = try await transport.fetch(urlRequest)
                    try Self.validate(status: response.statusCode, model: configuration.model, key: configuration.apiKey)
                    var assembler = SSEAssembler()
                    for try await chunk in response.body {
                        try Task.checkCancellation()
                        for event in assembler.consume(chunk) {
                            continuation.yield(event)
                        }
                    }
                    for event in assembler.finish() {
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch let error as LLMClientError {
                    continuation.finish(throwing: error)
                } catch let error as URLError {
                    continuation.finish(throwing: Self.map(error))
                } catch {
                    continuation.finish(throwing: LLMClientError.unreachable(.network))
                }
            }
            continuation.onTermination = { reason in
                if case .cancelled = reason { task.cancel() }
            }
        }
    }

    func testConnection() async throws {
        try Self.ensureKey(configuration)
        let url = try Self.endpoint(configuration.baseURL, path: "models")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
        Self.authorize(&request, key: configuration.apiKey)
        let response: LLMTransportResponse
        do {
            response = try await transport.fetch(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            throw Self.map(error)
        } catch let error as LLMClientError {
            throw error
        } catch {
            throw LLMClientError.unreachable(.network)
        }
        try Self.validate(status: response.statusCode, model: configuration.model, key: configuration.apiKey)
        for try await _ in response.body {}
    }

    func detectLocalOllama() async throws -> URL? {
        guard let url = URL(string: "http://127.0.0.1:11434/api/tags") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 1.5
        do {
            let response = try await transport.fetch(request)
            guard response.statusCode == 200 else { return nil }
            var data = Data()
            for try await chunk in response.body {
                data.append(chunk)
            }
            guard !data.isEmpty, (try? JSONSerialization.jsonObject(with: data)) != nil else { return nil }
            return URL(string: "http://127.0.0.1:11434/v1")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    private static func ensureKey(_ configuration: LLMClientConfiguration) throws {
        guard configuration.requiresAPIKey else { return }
        let key = configuration.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if key.isEmpty { throw LLMClientError.missingAPIKey }
    }

    private static func authorize(_ request: inout URLRequest, key: String?) {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return }
        request.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
    }

    private static func endpoint(_ baseURL: URL, path: String) throws -> URL {
        let trimmed = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: trimmed + "/" + path) else {
            throw LLMClientError.invalidResponse
        }
        return url
    }

    private static func chatRequest(_ configuration: LLMClientConfiguration, request: LLMRequest) throws -> URLRequest {
        let url = try endpoint(configuration.baseURL, path: "chat/completions")
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 60
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        authorize(&urlRequest, key: configuration.apiKey)
        var body: [String: Any] = [
            "model": configuration.model,
            "stream": true,
            "messages": request.messages.map(jsonMessage),
        ]
        if !request.tools.isEmpty {
            body["tools"] = request.tools.map(jsonTool)
        }
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)
        return urlRequest
    }

    private static func jsonMessage(_ message: LLMMessage) -> [String: Any] {
        switch message {
        case .system(let text):
            return ["role": "system", "content": text]
        case .user(let text):
            return ["role": "user", "content": text]
        case .assistant(let text, let toolCalls):
            var object: [String: Any] = ["role": "assistant", "content": text]
            if !toolCalls.isEmpty {
                object["tool_calls"] = toolCalls.map { call in
                    [
                        "id": call.id,
                        "type": "function",
                        "function": [
                            "name": call.name,
                            "arguments": call.argumentsJSON,
                        ],
                    ]
                }
            }
            return object
        case .tool(let callID, let content):
            return ["role": "tool", "tool_call_id": callID, "content": content]
        }
    }

    private static func jsonTool(_ tool: ToolDefinition) -> [String: Any] {
        let parameters = (try? JSONSerialization.jsonObject(with: Data(tool.inputSchemaJSON.utf8))) ?? ["type": "object"]
        return [
            "type": "function",
            "function": [
                "name": tool.name.rawValue,
                "description": tool.description,
                "parameters": parameters,
            ],
        ]
    }

    private static func validate(status: Int, model: String, key: String?) throws {
        switch status {
        case 200...299:
            return
        case 401, 403:
            throw LLMClientError.authenticationFailed
        case 404:
            throw LLMClientError.modelNotFound(redact(model, key: key))
        default:
            throw LLMClientError.invalidResponse
        }
    }

    private static func redact(_ text: String, key: String?) -> String {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard trimmed.count >= 4, text.contains(trimmed) else { return text }
        return text.replacingOccurrences(of: trimmed, with: "[redacted]")
    }

    private static func map(_ error: URLError) -> LLMClientError {
        switch error.code {
        case .timedOut:
            return .unreachable(.timedOut)
        case .appTransportSecurityRequiresSecureConnection:
            return .unreachable(.appTransportSecurity)
        default:
            return .unreachable(.network)
        }
    }
}

struct SSEAssembler {
    private var pendingBytes = Data()
    private var lineBuffer = ""
    private var think = ThinkSplitter()
    private var toolCalls: [Int: ToolAssembly] = [:]
    private var completed = Set<Int>()

    mutating func consume(_ data: Data) -> [LLMOutputChunk] {
        pendingBytes.append(data)
        let (text, remainder) = Self.validUTF8Prefix(pendingBytes)
        pendingBytes = remainder
        guard !text.isEmpty else { return [] }
        lineBuffer += text
        var output: [LLMOutputChunk] = []
        while let newline = lineBuffer.firstIndex(of: "\n") {
            var line = String(lineBuffer[..<newline])
            lineBuffer = String(lineBuffer[lineBuffer.index(after: newline)...])
            if line.hasSuffix("\r") { line.removeLast() }
            output.append(contentsOf: consumeLine(line))
        }
        return output
    }

    mutating func finish() -> [LLMOutputChunk] {
        var output: [LLMOutputChunk] = []
        if !pendingBytes.isEmpty, let text = String(data: pendingBytes, encoding: .utf8) {
            lineBuffer += text
            pendingBytes.removeAll()
        }
        if !lineBuffer.isEmpty {
            output.append(contentsOf: consumeLine(lineBuffer))
            lineBuffer = ""
        }
        output.append(contentsOf: think.finish())
        output.append(contentsOf: flushToolCalls())
        return output
    }

    private mutating func consumeLine(_ line: String) -> [LLMOutputChunk] {
        if line.isEmpty || line.hasPrefix(":") || line.hasPrefix("event:") { return [] }
        guard line.hasPrefix("data:") else { return [] }
        var payload = String(line.dropFirst(5))
        if payload.hasPrefix(" ") { payload.removeFirst() }
        if payload == "[DONE]" {
            return flushToolCalls()
        }
        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let choice = choices.first else {
            return []
        }
        var output: [LLMOutputChunk] = []
        let delta = choice["delta"] as? [String: Any] ?? [:]
        if let reasoning = stringField(delta["reasoning_content"]) {
            output.append(.reasoning(reasoning))
        }
        if let reasoning = stringField(delta["reasoning"]) {
            output.append(.reasoning(reasoning))
        }
        if let content = stringField(delta["content"]) {
            output.append(contentsOf: think.consume(content))
        }
        if let calls = delta["tool_calls"] as? [[String: Any]] {
            for call in calls {
                output.append(contentsOf: consumeToolDelta(call))
            }
        }
        if let finish = choice["finish_reason"] as? String, finish == "tool_calls" || finish == "stop" {
            output.append(contentsOf: flushToolCalls())
        }
        return output
    }

    private mutating func consumeToolDelta(_ object: [String: Any]) -> [LLMOutputChunk] {
        let index = object["index"] as? Int ?? 0
        let id = object["id"] as? String
        let function = object["function"] as? [String: Any]
        let name = function?["name"] as? String
        let arguments = function?["arguments"] as? String
        if toolCalls[index] == nil { toolCalls[index] = ToolAssembly() }
        if let id, !id.isEmpty { toolCalls[index]?.id = id }
        if let name, !name.isEmpty { toolCalls[index]?.name += name }
        if let arguments { toolCalls[index]?.arguments += arguments }
        let hasSignal = (id?.isEmpty == false) || (name?.isEmpty == false) || (arguments?.isEmpty == false)
        guard hasSignal else { return [] }
        return [.toolCallDelta(LLMToolCallDelta(index: index, id: id, nameFragment: name, argumentsJSONFragment: arguments))]
    }

    private mutating func flushToolCalls() -> [LLMOutputChunk] {
        var output: [LLMOutputChunk] = []
        for index in toolCalls.keys.sorted() where !completed.contains(index) {
            guard let call = toolCalls[index], !call.id.isEmpty, !call.name.isEmpty else { continue }
            completed.insert(index)
            output.append(.toolCall(LLMToolCall(id: call.id, name: call.name, argumentsJSON: call.arguments)))
        }
        return output
    }

    private func stringField(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return text
    }

    private static func validUTF8Prefix(_ data: Data) -> (String, Data) {
        guard !data.isEmpty else { return ("", Data()) }
        var end = data.count
        let floor = max(0, data.count - 3)
        while end >= floor && end > 0 {
            if let text = String(data: data.prefix(end), encoding: .utf8) {
                return (text, Data(data.dropFirst(end)))
            }
            end -= 1
            if end < floor { break }
        }
        return ("", data)
    }
}

private struct ToolAssembly {
    var id = ""
    var name = ""
    var arguments = ""
}

struct ThinkSplitter {
    private var inside = false
    private var pending = ""

    mutating func consume(_ text: String) -> [LLMOutputChunk] {
        pending += text
        var output: [LLMOutputChunk] = []
        while true {
            let marker = inside ? "</think>" : "<think>"
            if let range = pending.range(of: marker) {
                let piece = String(pending[..<range.lowerBound])
                if !piece.isEmpty {
                    output.append(inside ? .reasoning(piece) : .text(piece))
                }
                pending = String(pending[range.upperBound...])
                inside.toggle()
            } else {
                let hold = Self.holdCount(pending, marker: marker)
                let emitCount = pending.count - hold
                if emitCount > 0 {
                    let piece = String(pending.prefix(emitCount))
                    output.append(inside ? .reasoning(piece) : .text(piece))
                    pending = String(pending.dropFirst(emitCount))
                }
                break
            }
        }
        return output
    }

    mutating func finish() -> [LLMOutputChunk] {
        guard !pending.isEmpty else { return [] }
        let chunk: LLMOutputChunk = inside ? .reasoning(pending) : .text(pending)
        pending = ""
        return [chunk]
    }

    private static func holdCount(_ text: String, marker: String) -> Int {
        let limit = min(marker.count - 1, text.count)
        guard limit > 0 else { return 0 }
        for length in stride(from: limit, through: 1, by: -1) {
            if marker.hasPrefix(String(text.suffix(length))) {
                return length
            }
        }
        return 0
    }
}
