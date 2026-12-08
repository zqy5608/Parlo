import Foundation
import ParloKit
import SwiftData

/// Runs reply generation for every conversation. One instance is shared by
/// all windows, so a reply keeps streaming when you switch chats or windows.
@Observable
final class ChatEngine {
    /// Conversations with a reply in progress.
    private(set) var busyConversationIDs: Set<UUID> = []
    /// Assistant messages currently receiving streamed text.
    private(set) var streamingMessageIDs: Set<UUID> = []

    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]

    /// How often streamed text is written to the message, to keep re-renders cheap.
    private let flushInterval: Duration = .milliseconds(80)

    func isBusy(_ conversation: Conversation) -> Bool {
        busyConversationIDs.contains(conversation.id)
    }

    func send(_ text: String, in conversation: Conversation, using provider: Provider, model: String) {
        guard !isBusy(conversation), let context = conversation.modelContext else { return }
        context.insert(Message(role: .user, content: text, conversation: conversation))
        if conversation.title.isEmpty {
            conversation.title = Conversation.provisionalTitle(from: text)
        }
        conversation.updatedAt = .now
        startReply(in: conversation, using: provider, model: model)
    }

    /// Replaces the latest reply with a new one.
    func regenerate(_ message: Message, in conversation: Conversation, using provider: Provider, model: String) {
        guard !isBusy(conversation), let context = conversation.modelContext else { return }
        context.delete(message)
        startReply(in: conversation, using: provider, model: model)
    }

    func stop(_ conversation: Conversation) {
        tasks[conversation.id]?.cancel()
    }

    // MARK: - Private

    private func startReply(in conversation: Conversation, using provider: Provider, model: String) {
        guard let context = conversation.modelContext else { return }
        let history = conversation.orderedMessages
            .filter { $0.errorMessage == nil && !$0.content.isEmpty }
            .map { ChatMessage(role: $0.role.chatRole, content: $0.content) }
        let isFirstReply = !history.contains { $0.role == .assistant }

        let reply = Message(role: .assistant, content: "", modelID: model, conversation: conversation)
        context.insert(reply)

        let endpoint: ProviderEndpoint
        do {
            guard let resolved = try provider.endpoint() else {
                reply.errorMessage = String(localized: "The provider's base URL is not valid. Check it in Settings.")
                return
            }
            endpoint = resolved
        } catch {
            reply.errorMessage = error.localizedDescription
            return
        }

        let client = OpenAICompatibleClient(endpoint: endpoint)
        let conversationID = conversation.id
        busyConversationIDs.insert(conversationID)
        streamingMessageIDs.insert(reply.id)

        tasks[conversationID] = Task {
            let finished = await stream(client: client, model: model, history: history, into: reply)
            streamingMessageIDs.remove(reply.id)
            busyConversationIDs.remove(conversationID)
            tasks[conversationID] = nil
            guard Self.isAlive(conversation) else { return }
            conversation.updatedAt = .now

            if finished, isFirstReply, let userText = history.last(where: { $0.role == .user })?.content {
                await generateTitle(for: conversation, client: client, model: model, userText: userText, reply: reply.content)
            }
        }
    }

    /// Streams into `reply`. Returns true when the reply completed normally.
    private func stream(
        client: OpenAICompatibleClient,
        model: String,
        history: [ChatMessage],
        into reply: Message
    ) async -> Bool {
        var pendingText = ""
        var pendingReasoning = ""
        var lastFlush = ContinuousClock.now

        func flush() {
            guard Self.isAlive(reply) else { return }
            if !pendingText.isEmpty { reply.content += pendingText }
            if !pendingReasoning.isEmpty { reply.reasoning += pendingReasoning }
            pendingText = ""
            pendingReasoning = ""
            lastFlush = .now
        }

        do {
            for try await event in client.streamChat(model: model, messages: history) {
                switch event {
                case let .text(piece): pendingText += piece
                case let .reasoning(piece): pendingReasoning += piece
                case .usage: break
                }
                if ContinuousClock.now - lastFlush >= flushInterval { flush() }
            }
            flush()
        } catch {
            flush()
            if !Task.isCancelled, Self.isAlive(reply) {
                reply.errorMessage = error.localizedDescription
            }
            return false
        }

        guard Self.isAlive(reply) else { return false }
        let isEmpty = reply.content.isEmpty && reply.reasoning.isEmpty
        if Task.isCancelled {
            // Stopped before anything arrived: drop the empty reply.
            if isEmpty { reply.modelContext?.delete(reply) }
            return false
        }
        if isEmpty {
            reply.errorMessage = String(localized: "The model returned an empty response.")
            return false
        }
        return true
    }

    private func generateTitle(
        for conversation: Conversation,
        client: OpenAICompatibleClient,
        model: String,
        userText: String,
        reply: String
    ) async {
        let messages = TitleGeneration.messages(userText: userText, reply: reply)
        guard let raw = try? await client.complete(model: model, messages: messages) else { return }
        let title = TitleGeneration.cleanTitle(raw)
        if !title.isEmpty, Self.isAlive(conversation) {
            conversation.title = title
        }
    }

    /// False once the model was deleted, for example when its chat was removed mid-stream.
    private static func isAlive(_ model: some PersistentModel) -> Bool {
        !model.isDeleted && model.modelContext != nil
    }
}
