import SwiftData
import SwiftUI

struct ConversationListView: View {
    @Binding var selection: Conversation?

    @Environment(\.modelContext) private var modelContext
    @Environment(ChatEngine.self) private var engine
    @Environment(AppNavigation.self) private var navigation
    @Query(sort: \Conversation.updatedAt, order: .reverse)
    private var conversations: [Conversation]

    var body: some View {
        List(selection: $selection) {
            ForEach(conversations) { conversation in
                NavigationLink(value: conversation) {
                    ConversationRow(conversation: conversation, isBusy: engine.isBusy(conversation))
                }
            }
            .onDelete(perform: delete)
        }
        .navigationTitle("Parlo")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Settings", systemImage: "gearshape") {
                    navigation.isShowingSettings = true
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("New Chat", systemImage: "square.and.pencil", action: newConversation)
            }
        }
        .overlay {
            if conversations.isEmpty {
                ContentUnavailableView(
                    "No Chats Yet",
                    systemImage: "bubble.left",
                    description: Text("Tap the compose button to start a chat.")
                )
            }
        }
    }

    private func newConversation() {
        let conversation = Conversation()
        modelContext.insert(conversation)
        selection = conversation
    }

    private func delete(at offsets: IndexSet) {
        for index in offsets {
            let conversation = conversations[index]
            engine.stop(conversation)
            if selection == conversation { selection = nil }
            modelContext.delete(conversation)
        }
    }
}

private struct ConversationRow: View {
    let conversation: Conversation
    let isBusy: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(conversation.title.isEmpty ? String(localized: "New Chat") : conversation.title)
                    .lineLimit(1)
                Text(conversation.updatedAt, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isBusy {
                ProgressView()
                    .controlSize(.small)
            }
        }
    }
}

#Preview {
    NavigationStack {
        ConversationListView(selection: .constant(nil))
    }
    .previewEnvironment()
}
