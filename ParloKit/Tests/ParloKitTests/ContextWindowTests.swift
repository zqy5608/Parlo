import Foundation
import Testing
@testable import ParloKit

struct ContextWindowTests {
    private let call = ToolCall(id: "c", name: "f", arguments: "{}")

    private var conversation: [ChatMessage] {
        [
            ChatMessage(role: .system, content: "sys"),
            ChatMessage(role: .user, content: "u1"),
            ChatMessage(role: .assistant, content: "", toolCalls: [call]),
            .toolResult(for: call, content: "r"),
            ChatMessage(role: .assistant, content: "a1"),
            ChatMessage(role: .user, content: "u2"),
            ChatMessage(role: .assistant, content: "a2"),
        ]
    }

    @Test func keepsEverythingWithoutALimit() {
        #expect(ContextWindow.trim(conversation, limit: 0) == conversation)
        #expect(ContextWindow.trim(conversation, limit: 10) == conversation)
    }

    @Test func trimsToAUserMessageAndKeepsSystem() {
        let trimmed = ContextWindow.trim(conversation, limit: 4)
        // The last four are tool, a1, u2, a2; trimming moves on to u2.
        #expect(trimmed.map(\.content) == ["sys", "u2", "a2"])
    }

    @Test func estimatesTokens() {
        let english = ChatMessage(role: .user, content: String(repeating: "abcd", count: 100))
        let chinese = ChatMessage(role: .user, content: String(repeating: "中", count: 100))
        #expect(ContextWindow.estimatedTokens([english]) == 104)
        #expect(ContextWindow.estimatedTokens([chinese]) == 104)
    }

    @Test func summaryRequestIncludesPreviousSummaryAndToolCalls() {
        let request = ContextCompression.summaryRequest(model: "m", messages: conversation, previousSummary: "old notes")
        let prompt = request.messages[0].content
        #expect(prompt.contains("old notes"))
        #expect(prompt.contains("User: u1"))
        #expect(prompt.contains("[called f({})]"))
        #expect(!prompt.contains("System: sys"))
    }
}
