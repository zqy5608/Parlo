import Foundation
import ParloKit
import SwiftData

/// Turns the messages on screen into the request sent to the model: system
/// prompt, summary of older messages, message limit and sampling settings.
enum ChatContextBuilder {
    /// `path` runs from the first message to the one being answered.
    static func request(
        path: [Message],
        conversation: Conversation,
        assistant: Assistant,
        choice: ModelChoice,
        tools: [ToolDefinition] = [],
        extraSystemSections: [String] = []
    ) -> ChatRequest {
        var history = path
        if let summarized = conversation.summarizedThroughID,
           let index = history.firstIndex(where: { $0.id == summarized }) {
            history.removeSubrange(...index)
        }

        var messages: [ChatMessage] = []
        var systemPrompt = ([assistant.resolvedSystemPrompt(modelID: choice.model)] + extraSystemSections)
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        if !tools.isEmpty {
            // Tools that take dates need to know when "now" is.
            systemPrompt += (systemPrompt.isEmpty ? "" : "\n\n") + ToolDate.nowDescription()
        }
        if !systemPrompt.isEmpty {
            messages.append(ChatMessage(role: .system, content: systemPrompt))
        }
        if conversation.summarizedThroughID != nil, !conversation.summary.isEmpty {
            messages.append(ContextCompression.summaryMessage(conversation.summary))
        }
        messages += history.flatMap(\.chatMessages)
        messages = ContextWindow.trim(messages, limit: assistant.contextMessageLimit)

        let supportsEffort = choice.provider.kind.supportsReasoningEffort
        return ChatRequest(
            model: choice.model,
            messages: messages,
            parameters: GenerationParameters(
                temperature: assistant.temperature,
                topP: assistant.topP,
                maxOutputTokens: assistant.maxOutputTokens,
                reasoningEffort: supportsEffort ? (conversation.reasoningEffort ?? assistant.reasoningEffort) : nil
            ),
            tools: tools,
            runsInBackground: choice.provider.usesBackgroundResponses
        )
    }
}

extension Message {
    /// This message as sent to a model; empty for failed or empty messages.
    /// A reply that ran tools also brings one result message per call.
    var chatMessages: [ChatMessage] {
        let records = toolCalls
        let files = attachments.ordered
        let images = files.compactMap(\.chatAttachment)
        if role == .assistant, !records.isEmpty {
            // Thinking goes back with tool calls: some providers require it
            // to continue the turn.
            var messages = [ChatMessage(
                role: .assistant,
                content: content,
                attachments: images,
                reasoning: reasoning,
                reasoningSignature: reasoningSignature,
                toolCalls: records.map(\.call)
            )]
            for record in records {
                let result = record.isFinished ? record.result : "The tool call did not finish."
                messages.append(.toolResult(for: record.call, content: result))
            }
            return messages
        }
        guard errorMessage == nil else { return [] }
        // Documents go as text ahead of what the person wrote.
        let text = (files.compactMap(\.documentBlock) + (content.isEmpty ? [] : [content])).joined(separator: "\n\n")
        guard !text.isEmpty || !images.isEmpty else { return [] }
        return [ChatMessage(role: role.chatRole, content: text, attachments: images)]
    }
}

extension Assistant {
    /// The assistant a conversation belongs to, falling back to the default.
    static func forConversation(_ conversation: Conversation, in context: ModelContext) -> Assistant {
        if let id = conversation.assistantID,
           let assistant = try? context.fetch(FetchDescriptor<Assistant>(predicate: #Predicate { $0.id == id })).first {
            return assistant
        }
        return defaultAssistant(in: context)
    }
}
