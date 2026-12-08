import Foundation

/// How Parlo talks to an MCP server.
public enum MCPTransport: String, Codable, Sendable, CaseIterable {
    /// Streamable HTTP (protocol 2025-06-18): every message is its own POST.
    case streamableHTTP
    /// HTTP with server-sent events (protocol 2024-11-05): replies arrive on a
    /// long-lived GET stream.
    case sse
}

/// Where an MCP server lives and how to reach it.
public struct MCPServerConfig: Sendable, Hashable {
    public var url: URL
    public var transport: MCPTransport
    /// Sent with every request, typically `Authorization`.
    public var headers: [String: String]

    public init(url: URL, transport: MCPTransport, headers: [String: String] = [:]) {
        self.url = url
        self.transport = transport
        self.headers = headers
    }
}

/// A tool an MCP server offers.
public struct MCPTool: Sendable, Hashable, Codable {
    public let name: String
    public let description: String
    /// The JSON Schema of the tool's arguments.
    public let inputSchema: JSONValue

    /// The schema of a tool that takes no arguments.
    public static let emptySchema: JSONValue = ["type": "object", "properties": [:]]

    public init(name: String, description: String = "", inputSchema: JSONValue = MCPTool.emptySchema) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }
}

/// What a tool call returned, flattened for a model to read.
public struct MCPToolResult: Sendable, Hashable {
    public let text: String
    /// Whether the tool reported a failure; `text` then describes it.
    public let isError: Bool

    public init(text: String, isError: Bool = false) {
        self.text = text
        self.isError = isError
    }
}

public enum MCPError: LocalizedError, Sendable, Equatable {
    /// The server answered with a non-success status.
    case http(status: Int, message: String?)
    /// The server answered with a JSON-RPC error.
    case rpc(code: Int, message: String)
    /// The response could not be understood.
    case invalidResponse
    /// The server did not answer within the time limit.
    case timeout
    /// The connection closed before the server answered.
    case notConnected

    public var errorDescription: String? {
        switch self {
        case let .http(status, message):
            let detail = message.flatMap { $0.isEmpty ? nil : $0 }
                ?? HTTPURLResponse.localizedString(forStatusCode: status)
            return "The MCP server answered with HTTP \(status): \(detail)"
        case let .rpc(code, message):
            return "The MCP server reported an error: \(message) (code \(code))"
        case .invalidResponse:
            return "The MCP server sent a response that could not be read."
        case .timeout:
            return "The MCP server did not respond in time."
        case .notConnected:
            return "The connection to the MCP server closed."
        }
    }
}

/// A client for one MCP server, limited to listing and calling tools.
///
/// Calls may run concurrently; the client connects on first use and
/// reconnects after the connection drops or the server forgets the session.
public actor MCPClient {
    struct Timeouts {
        var request: Duration = .seconds(30)
        var toolCall: Duration = .seconds(120)
    }

    public nonisolated let config: MCPServerConfig
    /// `serverInfo.name` from the server's answer to `initialize`.
    public private(set) var serverName: String?

    private let session: URLSession
    private let timeouts: Timeouts
    private var isConnected = false
    private var connecting: Task<Void, any Error>?
    private var nextID = 0

    // Streamable HTTP
    private var sessionID: String?
    private var protocolVersion: String?

    // Legacy HTTP+SSE
    private var eventStream: Task<Void, Never>?
    /// Tells events of a stream that was since replaced from the current one.
    private var streamGeneration = 0
    private var messageEndpoint: URL?
    private var endpointWaiter: CheckedContinuation<URL, any Error>?
    private var pending: [Int: CheckedContinuation<JSONValue, any Error>] = [:]

    public init(config: MCPServerConfig, session: URLSession = .shared) {
        self.init(config: config, session: session, timeouts: Timeouts())
    }

    init(config: MCPServerConfig, session: URLSession, timeouts: Timeouts) {
        self.config = config
        self.session = session
        self.timeouts = timeouts
    }

    deinit {
        eventStream?.cancel()
    }

    /// Performs the `initialize` handshake. Does nothing when already connected.
    public func connect() async throws {
        if isConnected { return }
        if let connecting { return try await connecting.value }
        let task = Task { try await self.handshake() }
        connecting = task
        defer { connecting = nil }
        try await task.value
    }

    /// All tools the server offers, across every page.
    public func listTools() async throws -> [MCPTool] {
        var tools: [MCPTool] = []
        var cursor: String?
        var seenCursors: Set<String> = []
        repeat {
            let params: JSONValue? = cursor.map { ["cursor": .string($0)] }
            let page = Self.toolsPage(in: try await perform("tools/list", params: params, timeout: timeouts.request))
            tools += page.tools
            cursor = page.nextCursor
            // A server that repeats a cursor would otherwise loop forever.
            if let next = cursor, !seenCursors.insert(next).inserted { break }
        } while cursor != nil
        return tools
    }

    public func callTool(name: String, arguments: JSONValue) async throws -> MCPToolResult {
        let params: JSONValue = [
            "name": .string(name),
            "arguments": arguments.objectValue.map(JSONValue.object) ?? [:],
        ]
        return Self.toolResult(from: try await perform("tools/call", params: params, timeout: timeouts.toolCall))
    }

    /// Ends the session. Errors are ignored: the server cleans up on its own.
    public func close() async {
        connecting?.cancel()
        var request: URLRequest?
        if config.transport == .streamableHTTP, sessionID != nil {
            request = makeRequest(url: config.url, method: "DELETE")
            request?.timeoutInterval = 5
        }
        reset()
        if let request {
            _ = try? await session.data(for: request)
        }
    }

    // MARK: - Requests

    private func handshake() async throws {
        let version = config.transport == .sse ? "2024-11-05" : "2025-06-18"
        do {
            if config.transport == .sse { try await openEventStream() }
            let result = try await call("initialize", params: [
                "protocolVersion": .string(version),
                "capabilities": [:],
                "clientInfo": ["name": "Parlo", "version": "1.0"],
            ], timeout: timeouts.request)
            protocolVersion = result["protocolVersion"]?.stringValue ?? version
            serverName = result["serverInfo"]?["name"]?.stringValue
            try await notify("notifications/initialized")
            isConnected = true
        } catch {
            reset()
            throw error
        }
    }

    /// Connects if needed and sends a request, starting a new session once if
    /// the server no longer knows the current one.
    private func perform(_ method: String, params: JSONValue?, timeout: Duration) async throws -> JSONValue {
        try await connect()
        let usedSessionID = sessionID
        do {
            return try await call(method, params: params, timeout: timeout)
        } catch let MCPError.http(status, _) where status == 404 && config.transport == .streamableHTTP && usedSessionID != nil {
            // A concurrent call may already have started the new session.
            if sessionID == usedSessionID { reset() }
            try await connect()
            return try await call(method, params: params, timeout: timeout)
        }
    }

    private func call(_ method: String, params: JSONValue?, timeout: Duration) async throws -> JSONValue {
        nextID += 1
        let id = nextID
        let message = Self.request(id: id, method: method, params: params)
        let response = try await Self.withTimeout(timeout) { try await self.send(message, id: id) }
        return try Self.result(of: response)
    }

    private func send(_ message: JSONValue, id: Int) async throws -> JSONValue {
        switch config.transport {
        case .streamableHTTP:
            guard let response = try await post(message, id: id) else { throw MCPError.invalidResponse }
            return response
        case .sse:
            return try await sendOverEventStream(message, id: id)
        }
    }

    private func notify(_ method: String) async throws {
        let message = Self.notification(method: method)
        switch config.transport {
        case .streamableHTTP: _ = try await post(message, id: nil)
        case .sse: try await postToEndpoint(message)
        }
    }

    /// Replies to a request the server sent us, such as `ping`.
    private func answer(_ serverRequest: JSONValue) async {
        let reply = Self.reply(toServerRequest: serverRequest)
        switch config.transport {
        case .streamableHTTP: _ = try? await post(reply, id: nil)
        case .sse: try? await postToEndpoint(reply)
        }
    }

    private func makeRequest(url: URL, method: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        // Tool calls enforce their own time limit; this only catches dead connections.
        request.timeoutInterval = 300
        for (name, value) in config.headers where !name.isEmpty {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if config.transport == .streamableHTTP {
            if let protocolVersion { request.setValue(protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version") }
            if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        }
        return request
    }

    private func reset() {
        streamGeneration += 1
        eventStream?.cancel()
        eventStream = nil
        messageEndpoint = nil
        endpointWaiter?.resume(throwing: MCPError.notConnected)
        endpointWaiter = nil
        let waiting = pending
        pending = [:]
        for continuation in waiting.values { continuation.resume(throwing: MCPError.notConnected) }
        sessionID = nil
        protocolVersion = nil
        isConnected = false
    }

    // MARK: - Streamable HTTP

    /// POSTs one message and returns the response to it, or nil for a
    /// notification or response, whose reply has no body.
    private func post(_ message: JSONValue, id: Int?) async throws -> JSONValue? {
        var request = makeRequest(url: config.url, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = Data(message.jsonString.utf8)
        let (response, newSessionID) = try await Self.exchange(request, id: id, session: session) { [weak self] serverRequest in
            await self?.answer(serverRequest)
        }
        if message["method"] == "initialize" { sessionID = newSessionID }
        return response
    }

    /// Sends a request and reads its response, which comes either as plain
    /// JSON or as an event stream that may carry other messages first.
    private nonisolated static func exchange(
        _ request: URLRequest,
        id: Int?,
        session: URLSession,
        onServerRequest: @escaping @Sendable (JSONValue) async -> Void
    ) async throws -> (response: JSONValue?, sessionID: String?) {
        let (bytes, urlResponse) = try await session.bytes(for: request)
        guard let http = urlResponse as? HTTPURLResponse else { throw MCPError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw MCPError.http(status: http.statusCode, message: ProviderError.message(in: try await collect(bytes, limit: 64_000)))
        }
        let sessionID = http.value(forHTTPHeaderField: "Mcp-Session-Id")
        guard let id else { return (nil, sessionID) }

        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        guard contentType.contains("text/event-stream") else {
            let body = try await collect(bytes, limit: 32_000_000)
            guard let message = try? JSONDecoder().decode(JSONValue.self, from: body),
                  let response = Self.response(in: message, id: id)
            else { throw MCPError.invalidResponse }
            return (response, sessionID)
        }

        func handle(_ event: ServerSentEvent) async -> JSONValue? {
            for message in messages(in: event) {
                if isRequest(message) {
                    await onServerRequest(message)
                } else if let response = response(in: message, id: id) {
                    return response
                }
            }
            return nil
        }

        var splitter = LineSplitter()
        var parser = ServerSentEventParser()
        for try await byte in bytes {
            if let line = splitter.push(byte), let event = parser.feed(line: line), let response = await handle(event) {
                return (response, sessionID)
            }
        }
        if let line = splitter.flush(), let event = parser.feed(line: line), let response = await handle(event) {
            return (response, sessionID)
        }
        if let event = parser.finish(), let response = await handle(event) {
            return (response, sessionID)
        }
        throw MCPError.invalidResponse
    }

    // MARK: - Legacy HTTP+SSE

    /// Opens the GET stream and waits for the server to name the URL that
    /// takes our messages.
    private func openEventStream() async throws {
        streamGeneration += 1
        let generation = streamGeneration
        var request = makeRequest(url: config.url, method: "GET")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        // Some servers send no keep-alives, so allow long quiet periods.
        request.timeoutInterval = 600
        let session = session
        let onEvent: @Sendable (ServerSentEvent) async -> Void = { [weak self] event in
            await self?.receive(event, generation: generation)
        }
        let onEnd: @Sendable (any Error) async -> Void = { [weak self] error in
            await self?.streamEnded(error, generation: generation)
        }
        eventStream = Task.detached {
            do {
                try await Self.readEvents(request, session: session, onEvent: onEvent)
                await onEnd(MCPError.notConnected)
            } catch {
                await onEnd(error)
            }
        }
        _ = try await Self.withTimeout(timeouts.request) { try await self.waitForEndpoint() }
    }

    private nonisolated static func readEvents(
        _ request: URLRequest,
        session: URLSession,
        onEvent: @Sendable (ServerSentEvent) async -> Void
    ) async throws {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw MCPError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw MCPError.http(status: http.statusCode, message: ProviderError.message(in: try await collect(bytes, limit: 64_000)))
        }
        var splitter = LineSplitter()
        var parser = ServerSentEventParser()
        for try await byte in bytes {
            if let line = splitter.push(byte), let event = parser.feed(line: line) {
                await onEvent(event)
            }
        }
    }

    private func waitForEndpoint() async throws -> URL {
        if let messageEndpoint { return messageEndpoint }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                endpointWaiter = continuation
            }
        } onCancel: {
            Task { await self.failEndpointWaiter(CancellationError()) }
        }
    }

    private func failEndpointWaiter(_ error: any Error) {
        endpointWaiter?.resume(throwing: error)
        endpointWaiter = nil
    }

    private func receive(_ event: ServerSentEvent, generation: Int) {
        guard generation == streamGeneration else { return }
        if event.event == "endpoint" {
            let text = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
            guard messageEndpoint == nil, let url = URL(string: text, relativeTo: config.url)?.absoluteURL else { return }
            messageEndpoint = url
            endpointWaiter?.resume(returning: url)
            endpointWaiter = nil
            return
        }
        for message in Self.messages(in: event) {
            if Self.isRequest(message) {
                Task { await self.answer(message) }
            } else if let id = message["id"].flatMap(Self.requestID), message["method"] == nil {
                pending.removeValue(forKey: id)?.resume(returning: message)
            }
        }
    }

    private func streamEnded(_ error: any Error, generation: Int) {
        guard generation == streamGeneration else { return }
        let error = (error is CancellationError || (error as? URLError)?.code == .cancelled) ? MCPError.notConnected : error
        isConnected = false
        messageEndpoint = nil
        eventStream = nil
        endpointWaiter?.resume(throwing: error)
        endpointWaiter = nil
        let waiting = pending
        pending = [:]
        for continuation in waiting.values { continuation.resume(throwing: error) }
    }

    /// Registers the request before POSTing it, since the response can arrive
    /// on the stream before the POST itself returns.
    private func sendOverEventStream(_ message: JSONValue, id: Int) async throws -> JSONValue {
        guard messageEndpoint != nil else { throw MCPError.notConnected }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pending[id] = continuation
                Task { await self.deliver(message, id: id) }
            }
        } onCancel: {
            Task { await self.failPending(id, with: CancellationError()) }
        }
    }

    private func deliver(_ message: JSONValue, id: Int) async {
        do {
            try await postToEndpoint(message)
        } catch {
            failPending(id, with: error)
        }
    }

    private func failPending(_ id: Int, with error: any Error) {
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    /// POSTs a message to the endpoint the stream named. The reply body is
    /// ignored: the answer comes on the stream.
    private func postToEndpoint(_ message: JSONValue) async throws {
        guard let messageEndpoint else { throw MCPError.notConnected }
        var request = makeRequest(url: messageEndpoint, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(message.jsonString.utf8)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw MCPError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw MCPError.http(status: http.statusCode, message: ProviderError.message(in: data))
        }
    }

    // MARK: - Helpers

    private static func withTimeout<T: Sendable>(
        _ timeout: Duration,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask(operation: operation)
            group.addTask {
                try await Task.sleep(for: timeout)
                throw MCPError.timeout
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw MCPError.timeout }
            return result
        }
    }

    private static func collect(_ bytes: URLSession.AsyncBytes, limit: Int) async throws -> Data {
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count >= limit { break }
        }
        return data
    }
}

// MARK: - JSON-RPC messages

extension MCPClient {
    static func request(id: Int, method: String, params: JSONValue?) -> JSONValue {
        var message: [String: JSONValue] = ["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method)]
        if let params { message["params"] = params }
        return .object(message)
    }

    static func notification(method: String) -> JSONValue {
        ["jsonrpc": "2.0", "method": .string(method)]
    }

    /// The answer to a request from the server: `ping` succeeds, and anything
    /// else is refused, since Parlo declares no client capabilities.
    static func reply(toServerRequest message: JSONValue) -> JSONValue {
        let id = message["id"] ?? .null
        if message["method"] == "ping" {
            return ["jsonrpc": "2.0", "id": id, "result": [:]]
        }
        return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]]
    }

    static func isRequest(_ message: JSONValue) -> Bool {
        message["method"] != nil && message["id"] != nil
    }

    /// Request IDs are numbers we choose, but servers may echo them as strings.
    static func requestID(_ value: JSONValue) -> Int? {
        switch value {
        case let .number(number): Int(exactly: number)
        case let .string(text): Int(text)
        default: nil
        }
    }

    /// The JSON-RPC messages in one event of a stream; batches are flattened.
    static func messages(in event: ServerSentEvent) -> [JSONValue] {
        guard event.event == nil || event.event == "message",
              let message = try? JSONValue(parsing: event.data)
        else { return [] }
        return message.arrayValue ?? [message]
    }

    /// The response with the given ID in a message or batch.
    static func response(in message: JSONValue, id: Int) -> JSONValue? {
        (message.arrayValue ?? [message]).first { item in
            item["method"] == nil && item["id"].flatMap(requestID) == id
        }
    }

    /// The `result` of a response, or the error it carries.
    static func result(of response: JSONValue) throws -> JSONValue {
        if let error = response["error"], error != .null {
            throw MCPError.rpc(
                code: error["code"]?.intValue ?? 0,
                message: error["message"]?.stringValue ?? "Unknown error"
            )
        }
        guard let result = response["result"] else { throw MCPError.invalidResponse }
        return result
    }

    static func toolsPage(in result: JSONValue) -> (tools: [MCPTool], nextCursor: String?) {
        let tools = (result["tools"]?.arrayValue ?? []).compactMap { item -> MCPTool? in
            guard let name = item["name"]?.stringValue, !name.isEmpty else { return nil }
            let schema = item["inputSchema"].flatMap { $0.objectValue == nil ? nil : $0 } ?? MCPTool.emptySchema
            return MCPTool(name: name, description: item["description"]?.stringValue ?? "", inputSchema: schema)
        }
        let cursor = result["nextCursor"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        return (tools, cursor)
    }

    static func toolResult(from result: JSONValue) -> MCPToolResult {
        let parts = (result["content"]?.arrayValue ?? []).compactMap(text(of:))
        var text = parts.joined(separator: "\n\n")
        if parts.isEmpty, let structured = result["structuredContent"], structured != .null {
            text = structured.jsonString
        }
        return MCPToolResult(text: text, isError: result["isError"]?.boolValue ?? false)
    }

    private static func text(of item: JSONValue) -> String? {
        switch item["type"]?.stringValue {
        case "text":
            item["text"]?.stringValue
        case let kind? where kind == "image" || kind == "audio":
            "[\(kind): \(item["mimeType"]?.stringValue ?? "unknown type")]"
        case "resource":
            item["resource"]?["text"]?.stringValue ?? item["resource"]?["uri"]?.stringValue
        case "resource_link":
            item["uri"]?.stringValue
        default:
            nil
        }
    }
}
