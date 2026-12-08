import Foundation
import Testing
@testable import ParloKit

/// OpenAI Responses background mode: replies the server finishes on its own,
/// picked up again after the connection drops or the app closes.
struct BackgroundResponsesTests {
    private let backgroundRequest = ChatRequest(model: "gpt-test", messages: [ChatMessage(role: .user, content: "Hi")], runsInBackground: true)

    @Test func asksForBackgroundModeAndStorage() throws {
        let body = try jsonBody(OpenAIResponses.chatRequest(backgroundRequest, endpoint: testEndpoint))
        #expect(body["background"] == true)
        #expect(body["store"] == true)

        var foreground = backgroundRequest
        foreground.runsInBackground = false
        let plain = try jsonBody(OpenAIResponses.chatRequest(foreground, endpoint: testEndpoint))
        #expect(plain["background"] == nil)
        #expect(plain["store"] == false)
    }

    @Test func tracksCheckpointsOfBackgroundResponses() throws {
        var decoder = OpenAIResponses.makeDecoder()
        for event in ServerSentEventParser.events(in: Self.sse([created(background: true), delta("Hel", 1), delta("lo", 2)])) {
            _ = try decoder.decode(event)
        }
        #expect(decoder.checkpoint == ReplyCheckpoint(responseID: "resp_1", sequenceNumber: 2))
    }

    @Test func foregroundResponsesHaveNoCheckpoint() throws {
        var decoder = OpenAIResponses.makeDecoder()
        for event in ServerSentEventParser.events(in: Self.sse([created(background: false), delta("Hi", 1)])) {
            _ = try decoder.decode(event)
        }
        #expect(decoder.checkpoint == nil)
    }

    @Test func skipsEventsAlreadyReceived() throws {
        var decoder = OpenAIResponses.makeDecoder()
        decoder.resume(after: ReplyCheckpoint(responseID: "resp_1", sequenceNumber: 5))
        var text = ""
        for event in ServerSentEventParser.events(in: Self.sse([delta("old", 5), delta("new", 6)])) {
            for case let .text(piece) in try decoder.decode(event).events { text += piece }
        }
        #expect(text == "new")
        #expect(decoder.checkpoint?.sequenceNumber == 6)
    }

    @Test func buildsResumeAndCancelRequests() throws {
        let checkpoint = ReplyCheckpoint(responseID: "resp_1", sequenceNumber: 7)
        let resume = try #require(OpenAIResponses.resumeRequest(from: checkpoint, endpoint: testEndpoint))
        #expect(resume.httpMethod == "GET")
        #expect(resume.url?.absoluteString == "https://api.example.com/v1/responses/resp_1?stream=true&starting_after=7")
        #expect(resume.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")

        let cancel = try #require(OpenAIResponses.cancelRequest(responseID: "resp_1", endpoint: testEndpoint))
        #expect(cancel.httpMethod == "POST")
        #expect(cancel.url?.absoluteString == "https://api.example.com/v1/responses/resp_1/cancel")
        #expect(cancel.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")

        #expect(OpenAIChatCompletions.resumeRequest(from: checkpoint, endpoint: testEndpoint) == nil)
    }

    @Test func picksUpADroppedConnection() async throws {
        let (session, host) = ScriptedURLProtocol.session { request, _ in
            if request.httpMethod == "POST" {
                // The connection closes before the reply is done.
                return Self.streamReply([created(background: true), delta("Hel", 1)])
            }
            return Self.streamReply([delta("lo", 2), completed(3)])
        }
        let client = HTTPModelClient<OpenAIResponses>(endpoint: Self.endpoint(host), session: session)

        let (text, checkpoints) = try await Self.collect(client.stream(backgroundRequest))
        #expect(text == "Hello")
        #expect(checkpoints.last == ReplyCheckpoint(responseID: "resp_1", sequenceNumber: 3))

        let requests = ScriptedURLProtocol.requests(host: host).map(\.request)
        #expect(requests.count == 2)
        #expect(requests.last?.url?.query() == "stream=true&starting_after=1")
    }

    @Test func resumesFromACheckpoint() async throws {
        let (session, host) = ScriptedURLProtocol.session { _, _ in
            Self.streamReply([delta("lo", 2), completed(3)])
        }
        let client = HTTPModelClient<OpenAIResponses>(endpoint: Self.endpoint(host), session: session)
        let stream = try #require(client.resume(from: ReplyCheckpoint(responseID: "resp_1", sequenceNumber: 1)))

        let (text, _) = try await Self.collect(stream)
        #expect(text == "lo")
        #expect(ScriptedURLProtocol.requests(host: host).first?.request.url?.path() == "/v1/responses/resp_1")
    }

    @Test func stoppingCancelsTheResponse() async throws {
        let (session, host) = ScriptedURLProtocol.session { request, _ in
            if request.url?.path().hasSuffix("/cancel") == true { return .json(["status": "cancelled"]) }
            var reply = Self.streamReply([created(background: true), delta("Hel", 1)])
            reply.keepOpen = true
            return reply
        }
        let client = HTTPModelClient<OpenAIResponses>(endpoint: Self.endpoint(host), session: session)

        for try await event in client.stream(backgroundRequest) {
            if case .text = event { break }
        }

        var cancelled = false
        for _ in 0..<50 where !cancelled {
            cancelled = ScriptedURLProtocol.requests(host: host).contains {
                $0.request.httpMethod == "POST" && $0.request.url?.path() == "/v1/responses/resp_1/cancel"
            }
            if !cancelled { try await Task.sleep(for: .milliseconds(20)) }
        }
        #expect(cancelled)
    }

    @Test func foregroundStreamsDoNotReconnect() async throws {
        let (session, host) = ScriptedURLProtocol.session { _, _ in
            Self.streamReply([created(background: false), delta("Hel", 1)])
        }
        let client = HTTPModelClient<OpenAIResponses>(endpoint: Self.endpoint(host), session: session)
        var foreground = backgroundRequest
        foreground.runsInBackground = false

        let (text, checkpoints) = try await Self.collect(client.stream(foreground))
        #expect(text == "Hel")
        #expect(checkpoints.isEmpty)
        #expect(ScriptedURLProtocol.requests(host: host).count == 1)
    }

    // MARK: - Helpers

    private func created(background: Bool) -> JSONValue {
        [
            "type": "response.created",
            "sequence_number": 0,
            "response": ["id": "resp_1", "object": "response", "status": "in_progress", "background": .bool(background)],
        ]
    }

    private func delta(_ text: String, _ number: Int) -> JSONValue {
        ["type": "response.output_text.delta", "sequence_number": .number(Double(number)), "item_id": "msg_1", "delta": .string(text)]
    }

    private func completed(_ number: Int) -> JSONValue {
        [
            "type": "response.completed",
            "sequence_number": .number(Double(number)),
            "response": ["id": "resp_1", "status": "completed", "background": true, "output": [], "error": nil],
        ]
    }

    private static func sse(_ events: [JSONValue]) -> String {
        events.map { "event: \($0["type"]?.stringValue ?? "")\ndata: \($0.jsonString)\n\n" }.joined()
    }

    private static func streamReply(_ events: [JSONValue]) -> ScriptedURLProtocol.Reply {
        ScriptedURLProtocol.Reply(headers: ["Content-Type": "text/event-stream"], body: sse(events))
    }

    private static func endpoint(_ host: String) -> ProviderEndpoint {
        ProviderEndpoint(baseURL: URL(string: "https://\(host)/v1")!, apiKey: "sk-test")
    }

    private static func collect(_ stream: AsyncThrowingStream<StreamEvent, any Error>) async throws -> (String, [ReplyCheckpoint]) {
        var text = ""
        var checkpoints: [ReplyCheckpoint] = []
        for try await event in stream {
            switch event {
            case let .text(piece): text += piece
            case let .checkpoint(checkpoint): checkpoints.append(checkpoint)
            default: break
            }
        }
        return (text, checkpoints)
    }
}
