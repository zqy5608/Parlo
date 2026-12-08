import SwiftData
import SwiftUI

struct ConversationListView: View {
    @Binding var selection: Conversation?

    @Environment(\.modelContext) private var modelContext
    @Environment(ChatEngine.self) private var engine
    @Environment(AppNavigation.self) private var navigation
    @Query(sort: \Conversation.updatedAt, order: .reverse) private var conversations: [Conversation]
    @Query(sort: [SortDescriptor(\Assistant.sortIndex), SortDescriptor(\Assistant.createdAt)]) private var assistants: [Assistant]
    /// The assistant whose chats are listed; empty lists every chat.
    @AppStorage("assistantFilter") private var assistantFilter = ""

    @State private var query = ""
    @State private var searchMatches: [UUID: String] = [:]
    @State private var renaming: Conversation?
    @State private var newTitle = ""

    private var filterAssistant: Assistant? {
        UUID(uuidString: assistantFilter).flatMap { id in assistants.first { $0.id == id } }
    }

    private var listed: [Conversation] {
        guard let filterAssistant else { return conversations }
        return conversations.filter { ($0.assistantID ?? Assistant.defaultID) == filterAssistant.id }
    }

    var body: some View {
        List(selection: $selection) {
            if query.isEmpty {
                let pinned = listed.filter(\.isPinned)
                if !pinned.isEmpty {
                    Section("Pinned") {
                        rows(pinned)
                    }
                }
                Section {
                    rows(listed.filter { !$0.isPinned })
                }
            } else {
                rows(listed.filter { searchMatches[$0.id] != nil })
            }
        }
        .searchable(text: $query, prompt: Text("Search Chats"))
        .task(id: query) { search() }
        .navigationTitle(filterAssistant.map { "\($0.emoji) \($0.name)" } ?? "Parlo")
        .toolbarTitleMenu {
            Picker("Assistant", selection: $assistantFilter) {
                Label("All Chats", systemImage: "tray.full").tag("")
                ForEach(assistants) { assistant in
                    Text(verbatim: "\(assistant.emoji) \(assistant.name)").tag(assistant.id.uuidString)
                }
            }
        }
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
            if !query.isEmpty && listed.allSatisfy({ searchMatches[$0.id] == nil }) {
                ContentUnavailableView.search(text: query)
            } else if listed.isEmpty {
                ContentUnavailableView(
                    "No Chats Yet",
                    systemImage: "bubble.left",
                    description: Text("Tap the compose button to start a chat.")
                )
            }
        }
        .alert("Rename Chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Title", text: $newTitle)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { renaming?.title = title }
            }
        }
    }

    private func rows(_ items: [Conversation]) -> some View {
        ForEach(items) { conversation in
            NavigationLink(value: conversation) {
                ConversationRow(
                    conversation: conversation,
                    emoji: emoji(for: conversation),
                    snippet: query.isEmpty ? nil : searchMatches[conversation.id],
                    isBusy: engine.isBusy(conversation)
                )
            }
            .swipeActions(edge: .leading) {
                Button(conversation.isPinned ? "Unpin" : "Pin", systemImage: conversation.isPinned ? "pin.slash" : "pin") {
                    conversation.isPinned.toggle()
                }
                .tint(.orange)
            }
            .swipeActions(edge: .trailing) {
                Button("Delete", systemImage: "trash", role: .destructive) {
                    delete(conversation)
                }
            }
            .contextMenu {
                Button(conversation.isPinned ? "Unpin" : "Pin", systemImage: conversation.isPinned ? "pin.slash" : "pin") {
                    conversation.isPinned.toggle()
                }
                Button("Rename", systemImage: "pencil") {
                    newTitle = conversation.title
                    renaming = conversation
                }
                Menu("Move to Assistant", systemImage: "person.crop.circle") {
                    ForEach(assistants) { assistant in
                        Button {
                            conversation.assistantID = assistant.isDefault ? nil : assistant.id
                        } label: {
                            Text(verbatim: "\(assistant.emoji) \(assistant.name)")
                        }
                    }
                }
                Divider()
                Button("Delete", systemImage: "trash", role: .destructive) {
                    delete(conversation)
                }
            }
        }
    }

    private func emoji(for conversation: Conversation) -> String {
        let id = conversation.assistantID ?? Assistant.defaultID
        return assistants.first { $0.id == id }?.emoji ?? "✨"
    }

    /// Finds chats whose title or messages contain the query, with a snippet
    /// of the first matching message.
    private func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            searchMatches = [:]
            return
        }
        var matches: [UUID: String] = [:]
        for conversation in conversations where conversation.title.localizedStandardContains(text) {
            matches[conversation.id] = ""
        }
        let descriptor = FetchDescriptor<Message>(
            predicate: #Predicate { $0.content.localizedStandardContains(text) },
            sortBy: [SortDescriptor(\.createdAt)]
        )
        for message in (try? modelContext.fetch(descriptor)) ?? [] {
            guard let id = message.conversation?.id, matches[id]?.isEmpty ?? true else { continue }
            matches[id] = Self.snippet(of: message.content, around: text)
        }
        searchMatches = matches
    }

    /// A short excerpt of `content` centred on the first match.
    static func snippet(of content: String, around query: String) -> String {
        let flat = content.replacingOccurrences(of: "\n", with: " ")
        guard let range = flat.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return String(flat.prefix(80))
        }
        let start = flat.index(range.lowerBound, offsetBy: -30, limitedBy: flat.startIndex) ?? flat.startIndex
        let end = flat.index(range.upperBound, offsetBy: 60, limitedBy: flat.endIndex) ?? flat.endIndex
        return (start > flat.startIndex ? "…" : "") + flat[start..<end] + (end < flat.endIndex ? "…" : "")
    }

    private func newConversation() {
        let conversation = Conversation()
        conversation.assistantID = filterAssistant.flatMap { $0.isDefault ? nil : $0.id }
        modelContext.insert(conversation)
        selection = conversation
    }

    private func delete(_ conversation: Conversation) {
        engine.stop(conversation)
        if selection == conversation { selection = nil }
        modelContext.delete(conversation)
    }
}

private struct ConversationRow: View {
    let conversation: Conversation
    let emoji: String
    let snippet: String?
    let isBusy: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: emoji)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(conversation.title.isEmpty ? String(localized: "New Chat") : conversation.title)
                    .lineLimit(1)
                if let snippet, !snippet.isEmpty {
                    Text(verbatim: snippet)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } else {
                    Text(conversation.updatedAt, format: .relative(presentation: .named))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if isBusy {
                ProgressView()
                    .controlSize(.small)
            } else if conversation.isPinned {
                Image(systemName: "pin.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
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
