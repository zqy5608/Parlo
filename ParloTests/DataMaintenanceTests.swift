import Foundation
import SwiftData
import Testing
@testable import Parlo

@MainActor
struct DataMaintenanceTests {
    private let container: ModelContainer
    private var context: ModelContext { container.mainContext }

    init() throws {
        container = try ModelContainer(for: Schema(ParloSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    @Test func removesOnlyChatsThatWereNeverUsed() throws {
        context.insert(Conversation())
        context.insert(Conversation(title: "Named"))

        let drafted = Conversation()
        drafted.draft = "Half a question"
        context.insert(drafted)

        let sent = Conversation()
        context.insert(sent)
        context.insert(Message(role: .user, content: "Hi", conversation: sent))

        let attached = Conversation()
        context.insert(attached)
        attached.draftAttachments.append(MessageAttachment(filename: "a.txt", mimeType: "text/plain", data: Data([1])))

        let pinned = Conversation()
        pinned.isPinned = true
        context.insert(pinned)
        try context.save()

        DataMaintenance.removeUntouchedChats(in: context)

        let remaining = try context.fetch(FetchDescriptor<Conversation>())
        #expect(remaining.count == 5)
        #expect(remaining.contains { $0.title == "Named" })
        #expect(remaining.contains { $0.draft == "Half a question" })
        #expect(remaining.contains { $0.id == sent.id })
        #expect(remaining.contains { $0.id == attached.id })
        #expect(remaining.contains { $0.id == pinned.id })
    }
}
