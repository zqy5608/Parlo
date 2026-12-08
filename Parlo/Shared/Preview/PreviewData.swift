#if DEBUG
import SwiftData
import SwiftUI

/// In-memory store with sample content for SwiftUI previews.
enum PreviewData {
    static let container: ModelContainer = {
        let container = try! ModelContainer(
            for: Schema(ParloSchema.models),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        container.mainContext.insert(sampleProvider)
        container.mainContext.insert(sampleConversation)
        _ = Assistant.defaultAssistant(in: container.mainContext)
        container.mainContext.insert(Assistant(name: "Translator", emoji: "🌐", systemPrompt: "Translate the user's text."))
        return container
    }()

    static let sampleProvider = Provider(
        name: "Example",
        baseURL: "https://api.example.com/v1",
        modelIDs: ["example-chat", "example-reasoner"]
    )

    static let sampleConversation: Conversation = {
        let conversation = Conversation(title: "Trip ideas")
        let question = Message(
            role: .user,
            content: "Suggest a weekend trip near Shanghai.",
            createdAt: .now.addingTimeInterval(-60)
        )
        let answer = Message(
            role: .assistant,
            content: """
                **Hangzhou** works well:

                1. West Lake in the morning
                2. Tea fields in Longjing village in the afternoon

                The train takes about `45 min`.
                """,
            modelID: "example-chat"
        )
        answer.reasoning = "The user wants something close to Shanghai and short."
        answer.parentID = question.id
        conversation.messages = [question, answer]
        conversation.currentLeafID = answer.id
        return conversation
    }()
}

extension View {
    /// Supplies the model container and app objects that Parlo views expect.
    func previewEnvironment() -> some View {
        modelContainer(PreviewData.container)
            .environment(ChatEngine())
            .environment(AppNavigation())
    }
}
#endif
