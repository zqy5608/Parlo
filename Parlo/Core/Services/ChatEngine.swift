import Foundation
import OSLog
import ParloKit
import SwiftData

/// The model a reply is generated with.
struct ModelChoice {
    let provider: Provider
    let model: String
}

/// Runs reply generation for every conversation. One instance is shared by
/// all windows, so a reply keeps streaming when you switch chats or windows.
@Observable
final class ChatEngine {
    /// Conversations with a reply in progress.
    private(set) var busyConversationIDs: Set<UUID> = []
    /// Assistant messages currently receiving streamed text.
    private(set) var streamingMessageIDs: Set<UUID> = []
    /// Conversations whose context is being summarized.
    private(set) var compressingConversationIDs: Set<UUID> = []
    /// Tool calls waiting for the person to approve or answer them.
    private(set) var waitingCallIDs: Set<String> = []
    /// Characters streamed by every reply since launch, for background progress.
    @ObservationIgnored private(set) var streamedCharacters = 0

    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    /// Where each provider's key rotation continues, so several keys share the load.
    @ObservationIgnored private var keyCursor: [UUID: Int] = [:]

    @ObservationIgnored private var approvals: [String: CheckedContinuation<ToolApproval, Never>] = [:]
    @ObservationIgnored private var answers: [String: CheckedContinuation<String?, Never>] = [:]

    /// How often streamed text is written to the message, to keep re-renders cheap.
    private let flushInterval: Duration = .milliseconds(80)
    /// Tool rounds one reply may take before it has to answer.
    static let maxToolRounds = 10
    private static let logger = Logger(subsystem: "com.bo0lean.parlo", category: "ChatEngine")
    /// Longest tool result passed to the model.
    private static let toolResultLimit = 60_000

    func isBusy(_ conversation: Conversation) -> Bool {
        busyConversationIDs.contains(conversation.id) || compressingConversationIDs.contains(conversation.id)
    }

    /// Waits while the conversation's reply streams. Returns false if the
    /// reply stopped to wait for the person to approve or answer a tool call.
    func waitForReply(in conversation: Conversation) async -> Bool {
        while busyConversationIDs.contains(conversation.id) {
            let calls = conversation.visibleMessages.last?.toolCalls ?? []
            if calls.contains(where: { waitingCallIDs.contains($0.id) }) { return false }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return true
    }

    // MARK: - Actions

    /// Adds a user message after the message on screen and replies to it.
    /// The conversation's draft attachments go with the message.
    func send(_ text: String, in conversation: Conversation, using choice: ModelChoice) {
        guard !isBusy(conversation), let context = conversation.modelContext else { return }
        // Read the parent before creating the message: once it belongs to the
        // conversation it would be the last visible message itself.
        let parentID = conversation.visibleMessages.last?.id
        let message = Message(role: .user, content: text, conversation: conversation)
        message.parentID = parentID
        context.insert(message)
        for attachment in conversation.draftAttachments.ordered {
            attachment.draftConversation = nil
            attachment.message = message
        }
        if conversation.title.isEmpty {
            let attachmentName = message.attachments.first?.filename ?? ""
            conversation.title = Conversation.provisionalTitle(from: text.isEmpty ? attachmentName : text)
        }
        startReply(to: message, in: conversation, using: choice)
    }

    /// Adds a new version of a reply; the old one stays as a sibling.
    func regenerate(_ message: Message, in conversation: Conversation, using choice: ModelChoice) {
        guard !isBusy(conversation) else { return }
        let path = conversation.visibleMessages
        // A reply can span several messages (tool rounds); start over from
        // the user message it answers.
        guard let index = path.firstIndex(where: { $0.id == message.id }),
              let question = path[...index].last(where: { $0.role == .user })
        else { return }
        startReply(to: question, in: conversation, using: choice)
    }

    /// Adds an edited copy of a user message as a new version and replies to it.
    func edit(_ message: Message, to text: String, in conversation: Conversation, using choice: ModelChoice) {
        guard !isBusy(conversation), let context = conversation.modelContext, message.role == .user else { return }
        let edited = Message(role: .user, content: text, conversation: conversation)
        edited.parentID = message.parentID
        context.insert(edited)
        for attachment in message.attachments.ordered {
            let copy = attachment.duplicate()
            context.insert(copy)
            copy.message = edited
        }
        startReply(to: edited, in: conversation, using: choice)
    }

    /// Shows another version of a message, continuing to its newest reply.
    func showVersion(_ message: Message, in conversation: Conversation) {
        guard !isBusy(conversation) else { return }
        let tree = MessageTree(conversation.messages.filter { !$0.isDeleted }.map(\.treeNode))
        conversation.currentLeafID = tree.latestLeaf(from: message.id)
    }

    /// Deletes a message and everything that follows it on any branch.
    func delete(_ message: Message, in conversation: Conversation) {
        guard !isBusy(conversation), let context = conversation.modelContext else { return }
        let all = conversation.messages.filter { !$0.isDeleted }
        let tree = MessageTree(all.map(\.treeNode))
        var doomed: Set<UUID> = [message.id]
        var queue = [message.id]
        while let id = queue.popLast() {
            for child in tree.children(of: id) where doomed.insert(child).inserted {
                queue.append(child)
            }
        }
        let parent = tree.parent(of: message.id)
        for item in all where doomed.contains(item.id) {
            context.delete(item)
        }
        if let summarized = conversation.summarizedThroughID, doomed.contains(summarized) {
            conversation.summary = ""
            conversation.summarizedThroughID = nil
        }
        // Show a remaining sibling, or else the parent's branch.
        let remaining = tree.siblings(of: message.id).filter { !doomed.contains($0) }
        if let sibling = remaining.last {
            conversation.currentLeafID = tree.latestLeaf(from: sibling)
        } else {
            conversation.currentLeafID = parent
        }
    }

    func stop(_ conversation: Conversation) {
        tasks[conversation.id]?.cancel()
    }

    /// Picks up replies the server went on generating after Parlo closed
    /// (OpenAI Responses background mode), from where each one had got to.
    func resumeInterruptedReplies(in context: ModelContext) {
        let descriptor = FetchDescriptor<Message>(predicate: #Predicate { $0.resumeResponseID != nil })
        for reply in (try? context.fetch(descriptor)) ?? [] {
            guard let checkpoint = reply.checkpoint, let conversation = reply.conversation,
                  !busyConversationIDs.contains(conversation.id), !streamingMessageIDs.contains(reply.id)
            else { continue }
            let closedMessage = String(localized: "Parlo closed before the reply finished.")
            let provider = reply.providerID.flatMap { id in
                try? context.fetch(FetchDescriptor<Provider>(predicate: #Predicate { $0.id == id })).first
            }
            guard let provider, let clients = try? clients(for: provider) else {
                reply.checkpoint = nil
                reply.errorMessage = closedMessage
                continue
            }

            let conversationID = conversation.id
            busyConversationIDs.insert(conversationID)
            streamingMessageIDs.insert(reply.id)
            BackgroundReplies.shared.replyDidStart(in: self)
            tasks[conversationID] = Task {
                let outcome = await stream(clients: clients, into: reply) { client in
                    client.resume(from: checkpoint) ?? AsyncThrowingStream { $0.finish(throwing: ProviderError.unavailable(closedMessage)) }
                }
                // The tools the reply asked for would have run in the app;
                // regenerating the reply runs them.
                if let outcome, !outcome.toolCalls.isEmpty, Self.isAlive(reply) {
                    reply.toolCalls = outcome.toolCalls.map {
                        ToolCallRecord(call: $0, status: .failed, result: "Parlo closed before this tool could run.")
                    }
                }
                streamingMessageIDs.remove(reply.id)
                busyConversationIDs.remove(conversationID)
                tasks[conversationID] = nil
                if Self.isAlive(conversation) { conversation.updatedAt = .now }
            }
        }
    }

    /// Records the person's decision about a tool call waiting for approval.
    func resolveApproval(of callID: String, with approval: ToolApproval) {
        waitingCallIDs.remove(callID)
        approvals.removeValue(forKey: callID)?.resume(returning: approval)
    }

    /// Answers an `ask_user` call; nil skips the question.
    func answer(_ callID: String, with text: String?) {
        waitingCallIDs.remove(callID)
        answers.removeValue(forKey: callID)?.resume(returning: text)
    }

    /// Summarizes the chat on screen, except the latest exchange, into a
    /// summary that replaces those messages in later requests.
    func compressContext(of conversation: Conversation, using choice: ModelChoice) async throws {
        guard !isBusy(conversation) else { return }
        let path = conversation.visibleMessages
        // Keep the last user message and what follows it verbatim.
        guard let lastQuestion = path.lastIndex(where: { $0.role == .user }), lastQuestion > 0 else { return }
        let throughIndex = lastQuestion - 1
        let start = path.firstIndex { $0.id == conversation.summarizedThroughID }.map { $0 + 1 } ?? 0
        guard start <= throughIndex else { return }

        compressingConversationIDs.insert(conversation.id)
        defer { compressingConversationIDs.remove(conversation.id) }
        let messages = path[start...throughIndex].flatMap(\.chatMessages)
        let request = ContextCompression.summaryRequest(model: choice.model, messages: messages, previousSummary: conversation.summary)
        let summary = try await clients(for: choice.provider)[0].complete(request)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else { throw ProviderError.api(message: String(localized: "The model returned an empty response.")) }
        conversation.summary = summary
        conversation.summarizedThroughID = path[throughIndex].id
    }

    // MARK: - Replies

    private func startReply(to parent: Message, in conversation: Conversation, using choice: ModelChoice) {
        guard let context = conversation.modelContext else { return }
        let path = Array(Conversation.visiblePath(of: conversation.messages.filter { !$0.isDeleted }, leaf: parent.id)
            .prefix { $0.id != parent.id } + [parent])
        let assistant = Assistant.forConversation(conversation, in: context)
        let isFirstReply = !path.contains { $0.role == .assistant }

        let reply = Message(role: .assistant, content: "", modelID: choice.model, conversation: conversation)
        reply.parentID = parent.id
        reply.providerID = choice.provider.id
        context.insert(reply)
        conversation.currentLeafID = reply.id
        conversation.updatedAt = .now

        var clients: [any ModelClient]
        do {
            clients = try self.clients(for: choice.provider)
        } catch {
            reply.errorMessage = error.localizedDescription
            return
        }

        // The on-device model takes no tools.
        let groups: Set<ToolGroup> = choice.provider.kind == .appleOnDevice ? [] : ToolCatalog.enabledGroups(
            for: conversation,
            assistant: assistant,
            servers: (try? context.fetch(FetchDescriptor<MCPServer>())) ?? []
        )
        let conversationID = conversation.id
        busyConversationIDs.insert(conversationID)
        streamingMessageIDs.insert(reply.id)
        BackgroundReplies.shared.replyDidStart(in: self)

        let extraSections = PromptInjections.sections(conversation: conversation, assistant: assistant, path: path, groups: groups, context: context)

        tasks[conversationID] = Task {
            let toolbox = await ToolCatalog.toolbox(for: groups, in: context)
            var request = ChatContextBuilder.request(
                path: path,
                conversation: conversation,
                assistant: assistant,
                choice: choice,
                tools: toolbox.definitions,
                extraSystemSections: extraSections
            )
            var message = reply
            var finishedClient: (any ModelClient)?

            for round in 0... {
                guard let outcome = await stream(request, clients: clients, into: message) else { break }
                // Keep using the key that worked.
                clients = Array(clients[outcome.clientIndex...] + clients[..<outcome.clientIndex])
                finishedClient = clients[0]
                guard !outcome.toolCalls.isEmpty, round < Self.maxToolRounds else { break }

                message.toolCalls = outcome.toolCalls.map { ToolCallRecord(call: $0, status: .running) }
                await runTools(of: message, with: toolbox)
                guard !Task.isCancelled, Self.isAlive(message), Self.isAlive(conversation) else {
                    finishedClient = nil
                    break
                }

                request.messages += message.chatMessages
                let next = Message(role: .assistant, content: "", modelID: choice.model, conversation: conversation)
                next.parentID = message.id
                next.providerID = choice.provider.id
                context.insert(next)
                conversation.currentLeafID = next.id
                streamingMessageIDs.remove(message.id)
                streamingMessageIDs.insert(next.id)
                message = next
            }

            streamingMessageIDs.remove(message.id)
            busyConversationIDs.remove(conversationID)
            tasks[conversationID] = nil
            guard Self.isAlive(conversation) else { return }
            conversation.updatedAt = .now

            let userText = path.last(where: { $0.role == .user })?.content ?? ""
            let replyText = Self.isAlive(message) ? message.content : ""
            if let client = finishedClient, isFirstReply, !userText.isEmpty {
                await generateTitle(for: conversation, client: client, model: choice.model, userText: userText, reply: replyText)
            }
            if let client = finishedClient, groups.contains(.memory), MemorySettings.autoExtract, !userText.isEmpty {
                await learnMemories(from: [
                    ChatMessage(role: .user, content: userText),
                    ChatMessage(role: .assistant, content: replyText),
                ], client: client, model: choice.model, context: context)
            }
        }
    }

    // MARK: - Memory

    /// Asks the model what the exchange taught it about the person and
    /// saves that, skipping what is already known.
    private func learnMemories(from exchange: [ChatMessage], client: any ModelClient, model: String, context: ModelContext) async {
        let memories = MemoryEntry.all(in: context).map(\.record)
        let request = MemoryPrompts.extractionRequest(model: model, memories: memories, exchange: exchange)
        guard let reply = try? await client.complete(request), let changes = MemoryPrompts.parseChanges(reply) else { return }
        MemoryEntry.apply(changes, in: context)
    }

    /// Merges repeated memories and drops outdated ones. Returns how many
    /// memories there are afterward.
    func tidyMemories(using choice: ModelChoice, in context: ModelContext) async throws -> Int {
        let entries = MemoryEntry.all(in: context)
        guard entries.count > 1 else { return entries.count }
        let request = MemoryPrompts.consolidationRequest(model: choice.model, memories: entries.map(\.record))
        let reply = try await clients(for: choice.provider)[0].complete(request)
        guard let tidied = MemoryPrompts.parseConsolidated(reply), !tidied.isEmpty else {
            throw ProviderError.api(message: String(localized: "The model’s answer couldn’t be read. Try again or choose another model."))
        }
        // Keep entries whose text survived, so their IDs and dates stay.
        var remaining = tidied
        for entry in entries {
            if let index = remaining.firstIndex(where: { MemoryText.normalized($0) == MemoryText.normalized(entry.content) }) {
                remaining.remove(at: index)
            } else {
                context.delete(entry)
            }
        }
        for content in remaining { context.insert(MemoryEntry(content: content)) }
        return tidied.count
    }

    // MARK: - Tools

    /// Runs a reply's tool calls one after another, asking the person where
    /// needed, and stores each result on the message.
    private func runTools(of message: Message, with toolbox: Toolbox) async {
        func update(_ index: Int, _ change: (inout ToolCallRecord) -> Void) {
            guard Self.isAlive(message) else { return }
            var records = message.toolCalls
            guard records.indices.contains(index) else { return }
            change(&records[index])
            message.toolCalls = records
        }

        for (index, record) in message.toolCalls.enumerated() {
            guard !Task.isCancelled, Self.isAlive(message) else { break }
            let call = record.call

            if call.name == AskUserTool.name {
                update(index) { $0.status = .awaitingAnswer }
                let answer = await waitForAnswer(to: call.id)
                if let answer, !answer.isEmpty {
                    update(index) { $0.status = .succeeded; $0.result = answer }
                } else {
                    update(index) { $0.status = .denied; $0.result = "The person skipped the question." }
                }
                continue
            }

            guard let tool = toolbox.tool(named: call.name) else {
                update(index) { $0.status = .failed; $0.result = "There is no tool named \(call.name)." }
                continue
            }
            if tool.needsApproval, !ToolPermissions.isAlwaysAllowed(call.name) {
                update(index) { $0.status = .awaitingApproval }
                switch await waitForApproval(of: call.id) {
                case .deny:
                    update(index) { $0.status = .denied; $0.result = "The person declined to run this tool." }
                    continue
                case .alwaysAllow:
                    ToolPermissions.allowAlways(call.name)
                case .allow:
                    break
                }
            }
            guard !Task.isCancelled else { break }
            update(index) { $0.status = .running }
            do {
                let output = try await tool.perform(call.argumentsObject)
                var text = output.text
                if text.count > Self.toolResultLimit {
                    text = String(text.prefix(Self.toolResultLimit)) + "\n[Truncated]"
                }
                update(index) { $0.status = .succeeded; $0.result = text }
                for attachment in output.attachments { Self.attach(attachment, to: message) }
            } catch {
                update(index) { $0.status = .failed; $0.result = "Error: \(error.localizedDescription)" }
            }
        }

        // Stopped part way: every call still needs a result for the model.
        guard Self.isAlive(message) else { return }
        var records = message.toolCalls
        for index in records.indices where !records[index].isFinished {
            records[index].status = .failed
            records[index].result = "Stopped before the tool finished."
        }
        message.toolCalls = records
    }

    private func waitForApproval(of callID: String) async -> ToolApproval {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: .deny) }
                approvals[callID] = continuation
                waitingCallIDs.insert(callID)
            }
        } onCancel: {
            Task { @MainActor in self.resolveApproval(of: callID, with: .deny) }
        }
    }

    private func waitForAnswer(to callID: String) async -> String? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: nil) }
                answers[callID] = continuation
                waitingCallIDs.insert(callID)
            }
        } onCancel: {
            Task { @MainActor in self.answer(callID, with: nil) }
        }
    }

    /// One client per API key, starting where the provider's rotation left
    /// off. A keyless provider gets one client without a key.
    func clients(for provider: Provider) throws -> [any ModelClient] {
        if provider.kind == .appleOnDevice {
            if let reason = OnDeviceModelClient.localizedUnavailableReason { throw ProviderError.unavailable(reason) }
            return [OnDeviceModelClient()]
        }
        var keys = try provider.apiKeys()
        if keys.isEmpty { keys = [""] }
        if keys.count > 1 {
            let start = (keyCursor[provider.id] ?? 0) % keys.count
            keyCursor[provider.id] = start + 1
            keys = Array(keys[start...] + keys[..<start])
        }
        return try keys.map { key in
            guard let endpoint = provider.endpoint(apiKey: key) else {
                throw ProviderError.unavailable(String(localized: "The provider's base URL is not valid. Check it in Settings."))
            }
            return ModelClients.make(kind: provider.kind, endpoint: endpoint)
        }
    }

    /// What a finished stream produced.
    private struct StreamOutcome {
        /// The client in `clients` that completed the reply.
        let clientIndex: Int
        let toolCalls: [ToolCall]
    }

    /// Streams into `reply`, moving on to the next key when one is rejected
    /// before anything arrived. Returns nil when it failed or was stopped.
    private func stream(_ request: ChatRequest, clients: [any ModelClient], into reply: Message) async -> StreamOutcome? {
        await stream(clients: clients, into: reply) { $0.stream(request) }
    }

    /// Streams the events `open` gets from a client into `reply`.
    private func stream(
        clients: [any ModelClient],
        into reply: Message,
        opening open: (any ModelClient) -> AsyncThrowingStream<StreamEvent, any Error>
    ) async -> StreamOutcome? {
        var pendingText = ""
        var pendingReasoning = ""
        var pendingCheckpoint: ReplyCheckpoint?
        var lastFlush = ContinuousClock.now
        // A finished, failed or stopped reply has nothing left to pick up.
        defer { if Self.isAlive(reply) { reply.checkpoint = nil } }

        func flush() {
            guard Self.isAlive(reply) else { return }
            streamedCharacters += pendingText.count + pendingReasoning.count
            if !pendingText.isEmpty { reply.content += pendingText }
            if !pendingReasoning.isEmpty { reply.reasoning += pendingReasoning }
            // Stored with the text it follows, so the two always match.
            if let checkpoint = pendingCheckpoint {
                let isFirst = reply.checkpoint == nil
                reply.checkpoint = checkpoint
                // Save right away: the app may close before the next autosave.
                if isFirst { try? reply.modelContext?.save() }
            }
            pendingText = ""
            pendingReasoning = ""
            pendingCheckpoint = nil
            lastFlush = .now
        }

        for (index, client) in clients.enumerated() {
            var receivedAnything = false
            var toolCalls: [ToolCall] = []
            do {
                for try await event in open(client) {
                    receivedAnything = true
                    switch event {
                    case let .text(piece): pendingText += piece
                    case let .reasoning(piece): pendingReasoning += piece
                    case let .reasoningSignature(signature): if Self.isAlive(reply) { reply.reasoningSignature = signature }
                    case let .toolCall(call): toolCalls.append(call)
                    case let .image(image): Self.attach(image, to: reply)
                    case let .usage(usage): record(usage, on: reply)
                    case let .checkpoint(checkpoint): pendingCheckpoint = checkpoint
                    }
                    if ContinuousClock.now - lastFlush >= flushInterval { flush() }
                }
                flush()
            } catch {
                flush()
                let isLastKey = index == clients.count - 1
                if !receivedAnything, !isLastKey, !Task.isCancelled,
                   let providerError = error as? ProviderError, providerError.suggestsTryingAnotherKey {
                    continue
                }
                if !Task.isCancelled, Self.isAlive(reply) {
                    Self.logger.error("Reply failed: \(error.localizedDescription, privacy: .public)")
                    reply.errorMessage = error.localizedDescription
                }
                return nil
            }

            guard Self.isAlive(reply) else { return nil }
            let isEmpty = reply.content.isEmpty && reply.reasoning.isEmpty && toolCalls.isEmpty && reply.attachments.isEmpty
            if Task.isCancelled {
                // Stopped before anything arrived: drop the empty reply.
                if isEmpty, let conversation = reply.conversation {
                    conversation.currentLeafID = reply.parentID
                    reply.modelContext?.delete(reply)
                }
                return nil
            }
            if isEmpty {
                reply.errorMessage = String(localized: "The model returned an empty response.")
                return nil
            }
            return StreamOutcome(clientIndex: index, toolCalls: toolCalls)
        }
        return nil
    }

    /// Keeps an image a model or tool produced with the reply.
    private static func attach(_ attachment: ChatAttachment, to message: Message) {
        guard isAlive(message), let context = message.modelContext else { return }
        let stored = MessageAttachment(attachment)
        context.insert(stored)
        stored.message = message
    }

    private func record(_ usage: TokenUsage, on reply: Message) {
        guard Self.isAlive(reply) else { return }
        reply.inputTokens = max(reply.inputTokens, usage.inputTokens)
        reply.outputTokens = max(reply.outputTokens, usage.outputTokens)
        reply.cachedInputTokens = max(reply.cachedInputTokens, usage.cachedInputTokens)
        reply.reasoningTokens = max(reply.reasoningTokens, usage.reasoningTokens)
    }

    private func generateTitle(
        for conversation: Conversation,
        client: any ModelClient,
        model: String,
        userText: String,
        reply: String
    ) async {
        let request = ChatRequest(model: model, messages: TitleGeneration.messages(userText: userText, reply: reply))
        guard let raw = try? await client.complete(request) else { return }
        let title = TitleGeneration.cleanTitle(raw)
        if !title.isEmpty, Self.isAlive(conversation) {
            conversation.title = title
        }
    }

    /// False once the model was deleted, for example when its chat was removed mid-stream.
    static func isAlive(_ model: some PersistentModel) -> Bool {
        !model.isDeleted && model.modelContext != nil
    }
}
