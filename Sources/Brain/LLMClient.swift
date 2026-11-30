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
        "LLMClientConfiguration(endpoint: \(Self.safeEndpoint(baseURL)), requiresAPIKey: \(requiresAPIKey))"
    }

    static func safeEndpoint(_ url: URL) -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "invalid" }
        let scheme = components.scheme ?? "https"
        let host = components.host ?? ""
        let port = components.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)"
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

final class LLMRedirectGuard: NSObject, URLSessionTaskDelegate {
    static func allows(from source: URL?, to destination: URL?) -> Bool {
        guard let source, let destination,
              let scheme = source.scheme?.lowercased(), scheme == "http" || scheme == "https",
              scheme == destination.scheme?.lowercased(),
              let host = source.host?.lowercased(), host == destination.host?.lowercased(),
              destination.user == nil, destination.password == nil else { return false }
        let defaultPort = scheme == "https" ? 443 : 80
        return (source.port ?? defaultPort) == (destination.port ?? defaultPort)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        Self.allows(from: task.originalRequest?.url, to: request.url) ? request : nil
    }
}

struct LLMTransport: Sendable {
    var fetch: @Sendable (URLRequest) async throws -> LLMTransportResponse

    private static let productionSession = URLSession(
        configuration: .ephemeral, delegate: LLMRedirectGuard(), delegateQueue: nil
    )
    static let maxLineBytes = 256 * 1024
    static let maxResponseBytes = 8 * 1024 * 1024

    static func urlSession(_ session: URLSession = productionSession) -> LLMTransport {
        LLMTransport { request in
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw LLMClientError.invalidResponse
            }
            let stream = AsyncThrowingStream<Data, Error> { continuation in
                let task = Task {
                    do {
                        var line = Data()
                        var total = 0
                        for try await byte in bytes {
                            total += 1
                            guard total <= maxResponseBytes else {
                                throw LLMClientError.invalidResponse
                            }
                            line.append(byte)
                            if byte == 0x0A || line.count == 8 * 1024 {
                                if case .terminated = continuation.yield(line) { return }
                                line.removeAll(keepingCapacity: true)
                            }
                        }
                        if !line.isEmpty { continuation.yield(line) }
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
                        let events = assembler.consume(chunk)
                        if assembler.failed { throw LLMClientError.invalidResponse }
                        for event in events {
                            continuation.yield(event)
                        }
                        if assembler.shouldStop { break }
                    }
                    if assembler.failed { throw LLMClientError.invalidResponse }
                    for event in try assembler.finish() {
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch let error as LLMClientError {
                    continuation.finish(throwing: Self.scrub(error, key: configuration.apiKey, url: configuration.baseURL))
                } catch {
                    continuation.finish(throwing: Self.publicError(error, key: configuration.apiKey, url: configuration.baseURL))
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
        } catch {
            throw Self.publicError(error, key: configuration.apiKey, url: request.url)
        }
        try Self.validate(status: response.statusCode, model: configuration.model, key: configuration.apiKey)
        var body = Data()
        do {
            for try await chunk in response.body {
                guard chunk.count <= LLMTransport.maxResponseBytes - body.count else {
                    throw LLMClientError.invalidResponse
                }
                body.append(chunk)
            }
        } catch {
            throw Self.publicError(error, key: configuration.apiKey, url: request.url)
        }
        try Self.ensureModelListed(body, model: configuration.model, key: configuration.apiKey)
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
                guard chunk.count <= LLMTransport.maxResponseBytes - data.count else {
                    throw LLMClientError.invalidResponse
                }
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

    private static func ensureModelListed(_ data: Data, model: String, key: String?) throws {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMClientError.invalidResponse
        }
        let rows = json["data"] as? [[String: Any]] ?? []
        let names = Set(rows.compactMap { $0["id"] as? String })
        guard names.contains(model) else {
            throw LLMClientError.modelNotFound(redact(model, key: key))
        }
    }

    private static func publicError(_ error: Error, key: String?, url: URL?) -> Error {
        if error is CancellationError { return error }
        if let urlError = error as? URLError { return map(urlError) }
        if let client = error as? LLMClientError { return scrub(client, key: key, url: url) }
        return LLMClientError.unreachable(.network)
    }

    private static func scrub(_ error: LLMClientError, key: String?, url: URL?) -> LLMClientError {
        switch error {
        case .modelNotFound(let model):
            return .modelNotFound(redact(redactSensitive(model, url: url), key: key))
        default:
            return error
        }
    }

    private static func redact(_ text: String, key: String?) -> String {
        var output = text
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            output = output.replacingOccurrences(of: trimmed, with: "[redacted]")
        }
        return output
    }

    private static func redactSensitive(_ text: String, url: URL?) -> String {
        guard let components = url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }) else {
            return text
        }
        var output = text
        for secret in [components.user, components.password, components.query, components.fragment].compactMap({ $0 }) where secret.count >= 4 {
            output = output.replacingOccurrences(of: secret, with: "[redacted]")
        }
        if let items = components.queryItems {
            for item in items {
                guard let value = item.value, value.count >= 4 else { continue }
                output = output.replacingOccurrences(of: value, with: "[redacted]")
            }
        }
        return output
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
    private var receivedBytes = 0
    private var pendingBytes = Data()
    private var lineBuffer = ""
    private var think = ThinkSplitter()
    private var toolCalls: [Int: ToolAssembly] = [:]
    private var flushed = false
    private(set) var shouldStop = false
    private(set) var failed = false
    private var cleanEnd = false
    private var toolDeliveryBlocked = false

    mutating func consume(_ data: Data) -> [LLMOutputChunk] {
        if shouldStop { return [] }
        guard data.count <= LLMTransport.maxResponseBytes - receivedBytes else {
            failed = true
            shouldStop = true
            return []
        }
        receivedBytes += data.count
        pendingBytes.append(data)
        let (text, remainder) = Self.validUTF8Prefix(pendingBytes)
        pendingBytes = remainder
        guard !text.isEmpty else { return [] }
        lineBuffer += text
        var output: [LLMOutputChunk] = []
        var lineStart = lineBuffer.startIndex
        while !shouldStop, let newline = lineBuffer.unicodeScalars[lineStart...].firstIndex(of: "\n") {
            var line = String(lineBuffer.unicodeScalars[lineStart..<newline])
            lineStart = lineBuffer.unicodeScalars.index(after: newline)
            guard line.utf8.count <= LLMTransport.maxLineBytes else {
                failed = true
                shouldStop = true
                return []
            }
            if line.hasSuffix("\r") { line.removeLast() }
            output.append(contentsOf: consumeLine(line))
        }
        if lineStart != lineBuffer.startIndex {
            lineBuffer = String(lineBuffer.unicodeScalars[lineStart...])
        }
        if !shouldStop && lineBuffer.utf8.count + pendingBytes.count > LLMTransport.maxLineBytes {
            failed = true
            shouldStop = true
            return []
        }
        return output
    }

    mutating func finish() throws -> [LLMOutputChunk] {
        if failed || toolDeliveryBlocked {
            toolCalls.removeAll()
            throw LLMClientError.invalidResponse
        }
        var output: [LLMOutputChunk] = []
        if !shouldStop {
            if !pendingBytes.isEmpty, let text = String(data: pendingBytes, encoding: .utf8) {
                lineBuffer += text
                pendingBytes.removeAll()
            }
            if !lineBuffer.isEmpty {
                output.append(contentsOf: consumeLine(lineBuffer))
                lineBuffer = ""
            }
            if !shouldStop {
                output.append(contentsOf: think.finish())
            }
        }
        if failed || toolDeliveryBlocked {
            toolCalls.removeAll()
            throw LLMClientError.invalidResponse
        }
        if !cleanEnd {
            toolCalls.removeAll()
            throw LLMClientError.invalidResponse
        }
        if !toolCalls.isEmpty {
            output.append(contentsOf: emitCompleteTools())
        }
        if failed { throw LLMClientError.invalidResponse }
        return output
    }

    private mutating func consumeLine(_ line: String) -> [LLMOutputChunk] {
        if line.isEmpty || line.hasPrefix(":") || line.hasPrefix("event:") { return [] }
        guard line.hasPrefix("data:") else { return [] }
        var payload = String(line.dropFirst(5))
        if payload.hasPrefix(" ") { payload.removeFirst() }
        if payload == "[DONE]" {
            shouldStop = true
            if toolDeliveryBlocked {
                toolCalls.removeAll()
                failed = true
                return []
            }
            cleanEnd = true
            var output: [LLMOutputChunk] = []
            output.append(contentsOf: think.finish())
            output.append(contentsOf: emitCompleteTools())
            return output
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
        if let finish = choice["finish_reason"] as? String, !finish.isEmpty {
            if finish == "length" || finish == "content_filter" {
                toolDeliveryBlocked = true
                toolCalls.removeAll()
                failed = true
            } else {
                cleanEnd = true
                if finish == "tool_calls" || finish == "stop" {
                    output.append(contentsOf: emitCompleteTools())
                }
            }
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

    private mutating func emitCompleteTools() -> [LLMOutputChunk] {
        guard !toolDeliveryBlocked else {
            toolCalls.removeAll()
            failed = true
            return []
        }
        guard !flushed else { return [] }
        flushed = true
        var ready: [LLMOutputChunk] = []
        var incomplete = false
        for index in toolCalls.keys.sorted() {
            guard let call = toolCalls[index] else { continue }
            if call.id.isEmpty || call.name.isEmpty || !Self.isJSONObject(call.arguments) {
                incomplete = true
                continue
            }
            ready.append(.toolCall(LLMToolCall(id: call.id, name: call.name, argumentsJSON: call.arguments)))
        }
        toolCalls.removeAll()
        if incomplete {
            failed = true
            return []
        }
        return ready
    }

    private static func isJSONObject(_ text: String) -> Bool {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return false
        }
        return object is [String: Any]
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
