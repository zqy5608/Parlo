import Foundation
import ParloKit
import SwiftData
import UniformTypeIdentifiers

/// An image or document sent with a message, or an image a model produced.
///
/// Before sending, attachments wait in the input bar as the conversation's
/// draft attachments, so they survive layout changes like the draft text.
@Model
final class MessageAttachment {
    @Attribute(.unique) var id: UUID
    var filename: String
    var mimeType: String
    @Attribute(.externalStorage) var data: Data
    /// Text read from a document (PDF text, recognized text, a text file).
    /// Documents reach the model as this text; images go as images.
    var extractedText: String?
    /// Gemini's thought signature on an image the model produced.
    var signature: String?
    /// An image whose recognized text is sent instead of the image, for
    /// models that can't see images.
    var sendsAsText: Bool = false
    var createdAt: Date
    var message: Message?
    var draftConversation: Conversation?

    init(id: UUID = UUID(), filename: String, mimeType: String, data: Data, extractedText: String? = nil, signature: String? = nil, createdAt: Date = .now) {
        self.id = id
        self.filename = filename
        self.mimeType = mimeType
        self.data = data
        self.extractedText = extractedText
        self.signature = signature
        self.createdAt = createdAt
    }

    convenience init(_ attachment: ChatAttachment) {
        self.init(filename: attachment.filename, mimeType: attachment.mimeType, data: attachment.data, signature: attachment.signature)
    }

    var isImage: Bool { mimeType.hasPrefix("image/") }

    var contentType: UTType? { UTType(mimeType: mimeType) }

    /// A copy for another message, such as when a chat is branched.
    func duplicate() -> MessageAttachment {
        let copy = MessageAttachment(filename: filename, mimeType: mimeType, data: data, extractedText: extractedText, signature: signature, createdAt: createdAt)
        copy.sendsAsText = sendsAsText
        return copy
    }

    /// The attachment as sent to a model: images natively. Documents are
    /// sent as text in the message instead; see `Message.chatMessages`.
    var chatAttachment: ChatAttachment? {
        guard isImage, !sendsAsText else { return nil }
        return ChatAttachment(mimeType: mimeType, filename: filename, data: data, signature: signature)
    }

    /// A document's text wrapped so the model can tell files apart.
    var documentBlock: String? {
        guard !isImage || sendsAsText, let text = extractedText, !text.isEmpty else { return nil }
        return "<file name=\"\(filename)\">\n\(text)\n</file>"
    }
}

nonisolated extension Array where Element == MessageAttachment {
    /// SwiftData relationships are unordered; show attachments in the order added.
    var ordered: [MessageAttachment] {
        filter { !$0.isDeleted }.sorted { $0.createdAt < $1.createdAt }
    }
}
