import Foundation
import Synchronization
import Testing
@testable import ParloKit

struct MCPMessageTests {
    @Test func encodesRequestsAndNotifications() {
        let request = MCPClient.request(id: 3, method: "tools/call", params: ["name": "add", "arguments": ["a": 1]])
        #expect(request.jsonString == #"{"id":3,"jsonrpc":"2.0","method":"tools/call","params":{"arguments":{"a":1},"name":"add"}}"#)
        #expect(MCPClient.request(id: 1, method: "tools/list", params: nil).jsonString == #"{"id":1,"jsonrpc":"2.0","method":"tools/list"}"#)
        #expect(MCPClient.notification(method: "notifications/initialized").jsonString == #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
    }

    @Test func answersPingAndRefusesOtherServerRequests() {
        #expect(MCPClient.reply(toServerRequest: ["jsonrpc": "2.0", "id": "s1", "method": "ping"]) == ["jsonrpc": "2.0", "id": "s1", "result": [:]])
        let refusal = MCPClient.reply(toServerRequest: ["jsonrpc": "2.0", "id": 9, "method": "sampling/createMessage"])
        #expect(refusal["id"] == 9)
        #expect(refusal["error"]?["code"] == -32601)
    }

    @Test func convertsToolResultContentToText() {
        let result: JSONValue = [
            "content": [
                ["type": "text", "text": "First"],
                ["type": "image", "data": "AAAA", "mimeType": "image/png"],
                ["type": "audio", "data": "AAAA", "mimeType": "audio/wav"],
                ["type": "resource", "resource": ["uri": "file:///a.txt", "text": "Inline text"]],
                ["type": "resource", "resource": ["uri": "file:///b.bin", "blob": "AAAA"]],
                ["type": "resource_link", "uri": "https://example.com/doc", "name": "doc"],
                ["type": "something_new"],
            ],
            "isError": true,
        ]
        let converted = MCPClient.toolResult(from: result)
        #expect(converted.text == "First\n\n[image: image/png]\n\n[audio: audio/wav]\n\nInline text\n\nfile:///b.bin\n\nhttps://example.com/doc")
        #expect(converted.isError)
    }

    @Test func fallsBackToStructuredContent() {
        let result: JSONValue = ["content": [], "structuredContent": ["sum": 5]]
        #expect(MCPClient.toolResult(from: result) == MCPToolResult(text: #"{"sum":5}"#, isError: false))
        #expect(MCPClient.toolResult(from: [:]) == MCPToolResult(text: "", isError: false))
    }

    @Test func parsesToolsPageWithDefaults() {
        let page = MCPClient.toolsPage(in: [
            "tools": [
                ["name": "add", "description": "Adds", "inputSchema": ["type": "object", "properties": ["a": ["type": "number"]]]],
                ["name": "get_time"],
                ["description": "No name, skipped"],
            ],
            "nextCursor": "page-2",
        ])
        #expect(page.tools == [
            MCPTool(name: "add", description: "Adds", inputSchema: ["type": "object", "properties": ["a": ["type": "number"]]]),
            MCPTool(name: "get_time", description: "", inputSchema: ["type": "object", "properties": [:]]),
        ])
        #expect(page.nextCursor == "page-2")
        #expect(MCPClient.toolsPage(in: ["tools": [], "nextCursor": ""]).nextCursor == nil)
    }

    @Test func throwsJSONRPCErrors() {
        #expect(throws: MCPError.rpc(code: -32602, message: "Unknown tool: nope")) {
            try MCPClient.result(of: ["jsonrpc": "2.0", "id": 1, "error": ["code": -32602, "message": "Unknown tool: nope"]])
        }
        #expect(throws: MCPError.invalidResponse) {
            try MCPClient.result(of: ["jsonrpc": "2.0", "id": 1])
        }
    }

    @Test func findsResponsesInEventsAndBatches() {
        let events = ServerSentEventParser.events(in: """
        event: message
        data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"progress":1}}

        event: endpoint
        data: /messages

        data: [{"jsonrpc":"2.0","id":"7","result":{"ok":true}}]


        """)
        #expect(MCPClient.messages(in: events[0]).count == 1)
        #expect(MCPClient.messages(in: events[1]).isEmpty)
        let batch = MCPClient.messages(in: events[2])
        #expect(MCPClient.response(in: batch[0], id: 7)?["result"] == ["ok": true])
        #expect(MCPClient.response(in: MCPClient.messages(in: events[0])[0], id: 7) == nil)
    }

    @Test func toolRoundTripsThroughCodable() throws {
        let tool = MCPTool(name: "add", description: "Adds", inputSchema: ["type": "object"])
        let decoded = try JSONDecoder().decode(MCPTool.self, from: JSONEncoder().encode(tool))
        #expect(decoded == tool)
    }
}

/// A Streamable HTTP MCP server for the stub: plain JSON for initialize and
/// tools/list, an event stream for tools/call.
private func streamableServer(
    sessionID: String = "session-1",
    pages: Bool = false,
    knownSessions: SessionList? = nil
) -> ScriptedURLProtocol.Handler {
    { request, body in
        if request.httpMethod == "DELETE" { return .init(status: 200) }
        guard let message = try? JSONValue(parsing: String(decoding: body, as: UTF8.self)) else { return .init(status: 400) }
        guard let method = message["method"]?.stringValue, let id = message["id"] else { return .init(status: 202) }
        if let knownSessions, method != "initialize",
           !knownSessions.contains(request.value(forHTTPHeaderField: "Mcp-Session-Id") ?? "") {
            return .init(status: 404, body: #"{"jsonrpc":"2.0","id":null,"error":{"code":-32001,"message":"Session not found"}}"#)
        }
        switch method {
        case "initialize":
            knownSessions?.insert(sessionID)
            return .json(["jsonrpc": "2.0", "id": id, "result": [
                "protocolVersion": "2025-06-18",
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "Stub MCP", "version": "1"],
            ]], headers: ["Mcp-Session-Id": sessionID])
        case "tools/list":
            let tools: [JSONValue] = [
                ["name": "get_time", "description": "Current time"],
                ["name": "add", "inputSchema": ["type": "object", "properties": ["a": ["type": "number"], "b": ["type": "number"]]]],
            ]
            if pages, message["params"]?["cursor"] == nil {
                return .json(["jsonrpc": "2.0", "id": id, "result": ["tools": [tools[0]], "nextCursor": "2"]])
            }
            return .json(["jsonrpc": "2.0", "id": id, "result": ["tools": .array(pages ? [tools[1]] : tools)]])
        case "tools/call":
            guard message["params"]?["name"] == "add" else {
                let name = message["params"]?["name"]?.stringValue ?? ""
                return .json(["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": .string("Unknown tool: \(name)")]])
            }
            let a = message["params"]?["arguments"]?["a"]?.doubleValue ?? 0
            let b = message["params"]?["arguments"]?["b"]?.doubleValue ?? 0
            let response: JSONValue = ["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": .string("\(Int(a + b))")]]]]
            return .init(status: 200, headers: ["Content-Type": "text/event-stream"], body: """
            : keep-alive

            event: message
            data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"progressToken":1,"progress":0.5}}

            data: {"jsonrpc":"2.0","id":"server-ping","method":"ping"}

            event: message
            data: \(response.jsonString)


            """)
        default:
            return .json(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]])
        }
    }
}

/// The session IDs a stub server knows, so a test can make it forget them.
private final class SessionList: Sendable {
    private let ids = Mutex<Set<String>>([])
    func insert(_ id: String) { ids.withLock { _ = $0.insert(id) } }
    func contains(_ id: String) -> Bool { ids.withLock { $0.contains(id) } }
    func removeAll() { ids.withLock { $0.removeAll() } }
}

private func postedMessages(_ host: String) -> [(request: URLRequest, message: JSONValue)] {
    ScriptedURLProtocol.requests(host: host).compactMap { request, body in
        guard request.httpMethod == "POST", let message = try? JSONValue(parsing: String(decoding: body, as: UTF8.self)) else { return nil }
        return (request, message)
    }
}

struct MCPStreamableHTTPTests {
    @Test func connectsListsAndCallsTools() async throws {
        let (session, host) = ScriptedURLProtocol.session(handler: streamableServer(pages: true))
        let client = MCPClient(
            config: MCPServerConfig(url: URL(string: "https://\(host)/mcp")!, transport: .streamableHTTP, headers: ["Authorization": "Bearer secret"]),
            session: session
        )

        let tools = try await client.listTools()
        #expect(tools.map(\.name) == ["get_time", "add"])
        #expect(tools[0].inputSchema == MCPTool.emptySchema)
        #expect(await client.serverName == "Stub MCP")

        let result = try await client.callTool(name: "add", arguments: ["a": 2, "b": 3])
        #expect(result == MCPToolResult(text: "5", isError: false))

        let posts = postedMessages(host)
        #expect(posts.map { $0.message["method"]?.stringValue ?? "reply" } == [
            "initialize", "notifications/initialized", "tools/list", "tools/list", "tools/call", "reply",
        ])
        let initialize = posts[0]
        #expect(initialize.message["params"]?["protocolVersion"] == "2025-06-18")
        #expect(initialize.message["params"]?["clientInfo"] == ["name": "Parlo", "version": "1.0"])
        #expect(initialize.request.value(forHTTPHeaderField: "Mcp-Session-Id") == nil)
        #expect(initialize.request.value(forHTTPHeaderField: "MCP-Protocol-Version") == nil)
        for post in posts {
            #expect(post.request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            #expect(post.request.value(forHTTPHeaderField: "Accept") == "application/json, text/event-stream")
            #expect(post.request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        }
        for post in posts.dropFirst() {
            #expect(post.request.value(forHTTPHeaderField: "Mcp-Session-Id") == "session-1")
            #expect(post.request.value(forHTTPHeaderField: "MCP-Protocol-Version") == "2025-06-18")
        }
        #expect(posts[3].message["params"] == ["cursor": "2"])
        #expect(posts[4].message["params"] == ["name": "add", "arguments": ["a": 2, "b": 3]])
        // The server's ping inside the tools/call stream was answered.
        #expect(posts[5].message == ["jsonrpc": "2.0", "id": "server-ping", "result": [:]])
    }

    @Test func connectsOnlyOnce() async throws {
        let (session, host) = ScriptedURLProtocol.session(handler: streamableServer())
        let client = MCPClient(config: MCPServerConfig(url: URL(string: "https://\(host)/mcp")!, transport: .streamableHTTP), session: session)
        async let first: Void = client.connect()
        async let second: Void = client.connect()
        _ = try await (first, second)
        try await client.connect()
        _ = try await client.listTools()
        #expect(postedMessages(host).filter { $0.message["method"] == "initialize" }.count == 1)
    }

    @Test func reportsHTTPErrorsWithServerMessage() async throws {
        let (session, host) = ScriptedURLProtocol.session { _, _ in
            .init(status: 401, headers: ["Content-Type": "application/json"], body: #"{"error":{"message":"Bad token"}}"#)
        }
        let client = MCPClient(config: MCPServerConfig(url: URL(string: "https://\(host)/mcp")!, transport: .streamableHTTP), session: session)
        await #expect(throws: MCPError.http(status: 401, message: "Bad token")) {
            try await client.listTools()
        }
        #expect(MCPError.http(status: 401, message: "Bad token").localizedDescription == "The MCP server answered with HTTP 401: Bad token")
    }

    @Test func throwsRPCErrorFromToolCall() async throws {
        let (session, host) = ScriptedURLProtocol.session(handler: streamableServer())
        let client = MCPClient(config: MCPServerConfig(url: URL(string: "https://\(host)/mcp")!, transport: .streamableHTTP), session: session)
        await #expect(throws: MCPError.rpc(code: -32602, message: "Unknown tool: nope")) {
            try await client.callTool(name: "nope", arguments: .null)
        }
        // Arguments that are not an object are sent as an empty object.
        #expect(postedMessages(host).last?.message["params"] == ["name": "nope", "arguments": [:]])
    }

    @Test func startsNewSessionWhenServerForgetsIt() async throws {
        let known = SessionList()
        let (session, host) = ScriptedURLProtocol.session(handler: streamableServer(knownSessions: known))
        let client = MCPClient(config: MCPServerConfig(url: URL(string: "https://\(host)/mcp")!, transport: .streamableHTTP), session: session)
        try await client.connect()
        known.removeAll() // the server restarted
        let tools = try await client.listTools()
        #expect(tools.count == 2)
        #expect(postedMessages(host).compactMap { $0.message["method"]?.stringValue } == [
            "initialize", "notifications/initialized", "tools/list", "initialize", "notifications/initialized", "tools/list",
        ])

        // Calls that fail together start only one new session between them.
        known.removeAll()
        async let first = client.listTools()
        async let second = client.listTools()
        let (a, b) = try await (first, second)
        #expect(a.count == 2 && b.count == 2)
        #expect(postedMessages(host).filter { $0.message["method"] == "initialize" }.count == 3)
    }

    @Test func closeDeletesSession() async throws {
        let (session, host) = ScriptedURLProtocol.session(handler: streamableServer(sessionID: "abc"))
        let client = MCPClient(config: MCPServerConfig(url: URL(string: "https://\(host)/mcp")!, transport: .streamableHTTP), session: session)
        try await client.connect()
        await client.close()
        let delete = try #require(ScriptedURLProtocol.requests(host: host).last?.request)
        #expect(delete.httpMethod == "DELETE")
        #expect(delete.value(forHTTPHeaderField: "Mcp-Session-Id") == "abc")

        // The next call starts over with a new session.
        _ = try await client.listTools()
        #expect(postedMessages(host).filter { $0.message["method"] == "initialize" }.count == 2)
    }

    @Test func timesOutWhenServerHangs() async throws {
        let (session, host) = ScriptedURLProtocol.session { request, body in
            let message = try? JSONValue(parsing: String(decoding: body, as: UTF8.self))
            if message?["method"] == "tools/call" { return .hang }
            return streamableServer()(request, body)
        }
        let client = MCPClient(
            config: MCPServerConfig(url: URL(string: "https://\(host)/mcp")!, transport: .streamableHTTP),
            session: session,
            timeouts: .init(request: .seconds(5), toolCall: .milliseconds(200))
        )
        await #expect(throws: MCPError.timeout) {
            try await client.callTool(name: "add", arguments: [:])
        }
    }

    @Test func rejectsUnreadableResponse() async throws {
        let (session, host) = ScriptedURLProtocol.session { _, _ in
            .init(status: 200, headers: ["Content-Type": "text/event-stream"], body: "data: not json\n\n")
        }
        let client = MCPClient(config: MCPServerConfig(url: URL(string: "https://\(host)/mcp")!, transport: .streamableHTTP), session: session)
        await #expect(throws: MCPError.invalidResponse) {
            try await client.connect()
        }
    }
}

/// A legacy HTTP+SSE MCP server for the stub: the GET stream names the
/// message endpoint, and each POSTed request is answered on the stream.
private func legacyServer() -> ScriptedURLProtocol.Handler {
    { request, body in
        let host = request.url?.host() ?? ""
        if request.httpMethod == "GET" {
            return .init(status: 200, headers: ["Content-Type": "text/event-stream"], body: "event: endpoint\ndata: /messages?session=s1\n\n", keepOpen: true)
        }
        guard request.url?.path == "/messages", request.url?.query == "session=s1" else { return .init(status: 404) }
        guard let message = try? JSONValue(parsing: String(decoding: body, as: UTF8.self)),
              let method = message["method"]?.stringValue, let id = message["id"]
        else { return .init(status: 202, body: "Accepted") }
        let result: JSONValue = switch method {
        case "initialize": ["protocolVersion": "2024-11-05", "capabilities": [:], "serverInfo": ["name": "Legacy Stub"]]
        case "tools/list": ["tools": [["name": "echo", "description": "Echoes"]]]
        case "tools/call": ["content": [["type": "text", "text": message["params"]?["arguments"]?["text"] ?? ""]], "isError": false]
        default: [:]
        }
        let response: JSONValue = ["jsonrpc": "2.0", "id": id, "result": result]
        ScriptedURLProtocol.push("event: message\ndata: \(response.jsonString)\n\n", host: host)
        return .init(status: 202, body: "Accepted")
    }
}

struct MCPLegacySSETests {
    @Test func connectsListsAndCallsToolsOverEventStream() async throws {
        let (session, host) = ScriptedURLProtocol.session(handler: legacyServer())
        let client = MCPClient(
            config: MCPServerConfig(url: URL(string: "https://\(host)/sse")!, transport: .sse, headers: ["X-Key": "k"]),
            session: session
        )
        let tools = try await client.listTools()
        #expect(tools == [MCPTool(name: "echo", description: "Echoes")])
        #expect(await client.serverName == "Legacy Stub")
        #expect(try await client.callTool(name: "echo", arguments: ["text": "hi"]) == MCPToolResult(text: "hi"))

        let requests = ScriptedURLProtocol.requests(host: host)
        #expect(requests[0].request.httpMethod == "GET")
        #expect(requests[0].request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        let posts = postedMessages(host)
        #expect(posts.map { $0.message["method"]?.stringValue } == ["initialize", "notifications/initialized", "tools/list", "tools/call"])
        #expect(posts[0].message["params"]?["protocolVersion"] == "2024-11-05")
        #expect(posts.allSatisfy { $0.request.url?.absoluteString == "https://\(host)/messages?session=s1" })
        #expect(posts.allSatisfy { $0.request.value(forHTTPHeaderField: "X-Key") == "k" })
        await client.close()
    }

    @Test func failsPendingRequestsWhenStreamEnds() async throws {
        let (session, host) = ScriptedURLProtocol.session { request, body in
            let message = try? JSONValue(parsing: String(decoding: body, as: UTF8.self))
            if message?["method"] == "tools/call" {
                ScriptedURLProtocol.endStream(host: request.url?.host() ?? "")
                return .init(status: 202)
            }
            return legacyServer()(request, body)
        }
        let client = MCPClient(config: MCPServerConfig(url: URL(string: "https://\(host)/sse")!, transport: .sse), session: session)
        try await client.connect()
        await #expect(throws: MCPError.notConnected) {
            try await client.callTool(name: "echo", arguments: [:])
        }
    }

    @Test func reportsStreamHTTPErrors() async throws {
        let (session, host) = ScriptedURLProtocol.session { _, _ in .init(status: 403, body: "Forbidden here") }
        let client = MCPClient(config: MCPServerConfig(url: URL(string: "https://\(host)/sse")!, transport: .sse), session: session)
        await #expect(throws: MCPError.http(status: 403, message: "Forbidden here")) {
            try await client.connect()
        }
    }
}

/// Runs against `tools/mock_mcp_server.py`; set PARLO_MCP_LIVE=1 with the
/// server running to include it.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PARLO_MCP_LIVE"] != nil))
struct MCPLiveMockServerTests {
    @Test(arguments: [
        MCPServerConfig(url: URL(string: "http://127.0.0.1:8766/mcp")!, transport: .streamableHTTP),
        MCPServerConfig(url: URL(string: "http://127.0.0.1:8766/sse")!, transport: .sse),
    ])
    func talksToMockServer(config: MCPServerConfig) async throws {
        let client = MCPClient(config: config)
        let tools = try await client.listTools()
        #expect(Set(tools.map(\.name)) == ["get_time", "add"])
        #expect(await client.serverName == "Parlo Mock MCP")
        #expect(try await client.callTool(name: "add", arguments: ["a": 2, "b": 3.5]).text == "5.5")
        #expect(try await client.callTool(name: "get_time", arguments: [:]).text.isEmpty == false)
        #expect(try await client.callTool(name: "add", arguments: ["a": "x"]).isError)
        await client.close()
    }
}

// MARK: - Stub

/// Serves scripted responses to a URLSession. Each session gets its own
/// host, so tests running in parallel do not see each other's requests.
final class ScriptedURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        /// Leaves the response open so `push` can send more data later.
        var keepOpen = false
        /// Never answers, like a server that hangs.
        var isHanging = false

        init(status: Int = 200, headers: [String: String] = [:], body: String = "", keepOpen: Bool = false) {
            self.status = status
            self.headers = headers
            self.body = Data(body.utf8)
            self.keepOpen = keepOpen
        }

        static func json(_ value: JSONValue, headers: [String: String] = [:]) -> Reply {
            Reply(status: 200, headers: headers.merging(["Content-Type": "application/json"]) { a, _ in a }, body: value.jsonString)
        }

        static var hang: Reply {
            var reply = Reply()
            reply.isHanging = true
            return reply
        }
    }

    typealias Handler = @Sendable (URLRequest, Data) -> Reply

    private struct Route {
        var handler: Handler
        var requests: [(request: URLRequest, body: Data)] = []
        var openStream: ScriptedURLProtocol?
    }

    private static let routes = Mutex<[String: Route]>([:])

    static func session(handler: @escaping Handler) -> (URLSession, host: String) {
        let host = "\(UUID().uuidString.lowercased()).stub.test"
        routes.withLock { $0[host] = Route(handler: handler) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ScriptedURLProtocol.self]
        return (URLSession(configuration: configuration), host)
    }

    static func requests(host: String) -> [(request: URLRequest, body: Data)] {
        routes.withLock { $0[host]?.requests ?? [] }
    }

    /// Sends more data on the host's open response.
    static func push(_ text: String, host: String) {
        guard let stream = routes.withLock({ $0[host]?.openStream }) else { return }
        stream.client?.urlProtocol(stream, didLoad: Data(text.utf8))
    }

    static func endStream(host: String) {
        guard let stream = routes.withLock({ route -> ScriptedURLProtocol? in
            defer { route[host]?.openStream = nil }
            return route[host]?.openStream
        }) else { return }
        stream.client?.urlProtocolDidFinishLoading(stream)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host() ?? ""
        let body = Self.body(of: request)
        let request = request
        guard let handler = Self.routes.withLock({ routes -> Handler? in
            routes[host]?.requests.append((request, body))
            return routes[host]?.handler
        }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let reply = handler(request, body)
        if reply.isHanging { return }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty { client?.urlProtocol(self, didLoad: reply.body) }
        if reply.keepOpen {
            Self.routes.withLock { $0[host]?.openStream = self }
        } else {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        let host = request.url?.host() ?? ""
        Self.routes.withLock { routes in
            if routes[host]?.openStream === self { routes[host]?.openStream = nil }
        }
    }

    /// URLSession hands protocols the body as a stream rather than `httpBody`.
    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
