import Foundation
import ParloKit
import SwiftData
import Testing
@testable import Parlo

/// Replies in OpenAI Responses background mode, against the mock server
/// (`python3 tools/mock_server.py`). Run with
/// `TEST_RUNNER_PARLO_MOCK_TEST=1 xcodebuild test … -only-testing:ParloTests/BackgroundReplyTests`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PARLO_MOCK_TEST"] == "1"))
struct BackgroundReplyTests {
    private let container: ModelContainer
    private var context: ModelContext { container.mainContext }
    private let engine = ChatEngine()
    private static let baseURL = "http://127.0.0.1:8765/v1"

    init() throws {
        container = try ModelContainer(for: Schema(ParloSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    @Test func picksUpADroppedConnection() async throws {
        let expected = try await reply(to: "Plan a weekend", background: false).content

        // The mock closes the first connection early for a message with "drop".
        let reply = try await reply(to: "Plan a weekend, then drop", background: true)
        #expect(reply.content == expected)
        #expect(reply.errorMessage == nil)
        #expect(reply.checkpoint == nil)
    }

    @Test func resumesAReplyAfterTheAppClosed() async throws {
        let expected = try await reply(to: "Plan a weekend", background: false).content
        let provider = try makeProvider(background: true)

        // What a closed app left behind: the start of a background reply and
        // where it had got to. The mock's dropped first connection stands in
        // for the app closing.
        let request = ChatRequest(model: "mock-chat", messages: [ChatMessage(role: .user, content: "Plan a weekend, then drop")], runsInBackground: true)
        let endpoint = try #require(provider.endpoint(apiKey: "test-key"))
        let (data, _) = try await URLSession.shared.data(for: OpenAIResponses.chatRequest(request, endpoint: endpoint))
        var partial = ""
        var checkpoint: ReplyCheckpoint?
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where line.hasPrefix("data: ") {
            let event = try JSONValue(parsing: String(line.dropFirst(6)))
            if event["type"] == "response.output_text.delta" { partial += event["delta"]?.stringValue ?? "" }
            if let id = event["response"]?["id"]?.stringValue { checkpoint = ReplyCheckpoint(responseID: id, sequenceNumber: 0) }
            if let number = event["sequence_number"]?.intValue { checkpoint?.sequenceNumber = number }
        }
        #expect(!partial.isEmpty && partial != expected)

        let conversation = Conversation(title: "Weekend")
        context.insert(conversation)
        let question = Message(role: .user, content: "Plan a weekend, then drop", conversation: conversation)
        context.insert(question)
        let reply = Message(role: .assistant, content: partial, modelID: "mock-chat", conversation: conversation)
        reply.parentID = question.id
        reply.providerID = provider.id
        reply.checkpoint = try #require(checkpoint)
        context.insert(reply)

        engine.resumeInterruptedReplies(in: context)
        #expect(engine.isBusy(conversation))
        _ = await engine.waitForReply(in: conversation)

        #expect(reply.content == expected)
        #expect(reply.errorMessage == nil)
        #expect(reply.checkpoint == nil)
    }

    @Test func expiredRepliesShowAnError() async throws {
        let provider = try makeProvider(background: true)
        let conversation = Conversation(title: "Old")
        context.insert(conversation)
        let reply = Message(role: .assistant, content: "Half a", modelID: "mock-chat", conversation: conversation)
        reply.providerID = provider.id
        reply.checkpoint = ReplyCheckpoint(responseID: "resp_gone", sequenceNumber: 4)
        context.insert(reply)

        engine.resumeInterruptedReplies(in: context)
        _ = await engine.waitForReply(in: conversation)

        #expect(reply.content == "Half a")
        #expect(reply.errorMessage?.contains("404") == true)
        #expect(reply.checkpoint == nil)
    }

    // MARK: - Helpers

    private func makeProvider(background: Bool) throws -> Provider {
        let provider = Provider(name: "Mock", kind: .openAIResponses, baseURL: Self.baseURL, modelIDs: ["mock-chat"])
        provider.backgroundResponses = background
        context.insert(provider)
        try provider.setAPIKeys(["test-key"])
        return provider
    }

    /// Sends `text` in a new chat and waits for the whole reply.
    private func reply(to text: String, background: Bool) async throws -> Message {
        let provider = try makeProvider(background: background)
        let conversation = Conversation()
        context.insert(conversation)
        engine.send(text, in: conversation, using: ModelChoice(provider: provider, model: "mock-chat"))
        _ = await engine.waitForReply(in: conversation)
        return try #require(conversation.visibleMessages.last { $0.role == .assistant })
    }
}
