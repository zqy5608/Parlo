import Foundation
import SwiftData

/// One-time fixes to stored data after the model gains features.
enum DataMaintenance {
    /// Chats saved before messages formed a tree have no parent links:
    /// chain each chat's messages by time so it reads as one branch.
    static func linkMessageTrees(in context: ModelContext) {
        let descriptor = FetchDescriptor<Conversation>(predicate: #Predicate { $0.currentLeafID == nil })
        guard let conversations = try? context.fetch(descriptor) else { return }
        for conversation in conversations {
            let messages = conversation.orderedMessages
            guard messages.count > 1, messages.dropFirst().allSatisfy({ $0.parentID == nil }) else { continue }
            for (previous, message) in zip(messages, messages.dropFirst()) {
                message.parentID = previous.id
            }
            conversation.currentLeafID = messages.last?.id
        }
    }

    /// New chats that were never used: nothing typed, sent or attached. Run
    /// once at launch, before any window or link can select one, so they
    /// don't pile up in the list.
    static func removeUntouchedChats(in context: ModelContext) {
        let descriptor = FetchDescriptor<Conversation>(predicate: #Predicate { $0.title == "" && $0.draft == "" && !$0.isPinned })
        for conversation in (try? context.fetch(descriptor)) ?? [] where conversation.messages.isEmpty && conversation.draftAttachments.isEmpty {
            context.delete(conversation)
        }
        try? context.save()
    }

    /// Tool calls left waiting when the app quit can no longer be answered.
    static func finishInterruptedToolCalls(in context: ModelContext) {
        let descriptor = FetchDescriptor<Message>(predicate: #Predicate { $0.toolCallsJSON != "" })
        for message in (try? context.fetch(descriptor)) ?? [] {
            var records = message.toolCalls
            guard records.contains(where: { !$0.isFinished }) else { continue }
            for index in records.indices where !records[index].isFinished {
                records[index].status = .failed
                records[index].result = "The app closed before the tool finished."
            }
            message.toolCalls = records
        }
    }
}
