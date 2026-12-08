import Foundation
import SwiftData

/// Turns items from the share extension into new chats, with the shared text
/// as the draft and the shared files waiting in the input bar.
final class ShareInboxImporter {
    static let shared = ShareInboxImporter()
    private var isImporting = false

    /// Imports every waiting item and returns the newest chat, if any.
    func importPending(into context: ModelContext, root: URL = ShareInbox.folderURL) async -> Conversation? {
        guard !isImporting else { return nil }
        isImporting = true
        defer { isImporting = false }

        var newest: Conversation?
        for item in ShareInbox.pendingItems(in: root) {
            let conversation = Conversation()
            conversation.draft = item.text
            context.insert(conversation)
            for url in item.files {
                guard let file = try? await AttachmentImporter.importFile(at: url) else { continue }
                let attachment = MessageAttachment(filename: file.filename, mimeType: file.mimeType, data: file.data, extractedText: file.extractedText)
                context.insert(attachment)
                attachment.draftConversation = conversation
            }
            ShareInbox.remove(item)
            newest = conversation
        }
        return newest
    }
}
