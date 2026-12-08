import SwiftData
import SwiftUI

struct ChatView: View {
    @Bindable var conversation: Conversation

    @Environment(ChatEngine.self) private var engine
    @Environment(AppNavigation.self) private var navigation
    @Query(sort: \Provider.createdAt) private var providers: [Provider]
    @Query private var messages: [Message]
    @AppStorage(DefaultModel.providerIDKey) private var defaultProviderID = ""
    @AppStorage(DefaultModel.modelIDKey) private var defaultModelID = ""

    /// Widest the transcript and input bar grow, so lines stay readable on
    /// wide windows such as an open iPhone Duo or an iPad.
    static let readableWidth: CGFloat = 760

    init(conversation: Conversation) {
        self.conversation = conversation
        let id = conversation.id
        _messages = Query(filter: #Predicate<Message> { $0.conversation?.id == id }, sort: \.createdAt)
    }

    var body: some View {
        let selection = currentSelection
        let isBusy = engine.isBusy(conversation)

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(messages) { message in
                        MessageView(
                            message: message,
                            isStreaming: engine.streamingMessageIDs.contains(message.id),
                            canRegenerate: !isBusy && message.role == .assistant && message.id == messages.last?.id,
                            onRegenerate: { regenerate(message) }
                        )
                    }
                }
                .frame(maxWidth: Self.readableWidth)
                .padding([.horizontal, .top])
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.last?.id) { _, lastID in
                // New rows enter the lazy stack with estimated heights, and
                // keeping the estimated bottom in view can leave the transcript
                // blank until they are measured. Scrolling to the row itself
                // measures it first. The last row ends the content (the gap above
                // the input bar is the inset's spacing), so this lands exactly at
                // the bottom and the size-change anchor keeps following the reply.
                guard let lastID else { return }
                proxy.scrollTo(lastID, anchor: .bottom)
            }
        }
        .overlay {
            if messages.isEmpty {
                EmptyChatView(hasProviders: !providers.isEmpty) {
                    navigation.isShowingSettings = true
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 16) {
            ChatInputBar(
                text: $conversation.draft,
                isBusy: isBusy,
                canSend: selection != nil,
                onSend: send,
                onStop: { engine.stop(conversation) }
            ) {
                ModelMenu(
                    providers: providers,
                    selection: selection,
                    onSelect: select,
                    onManage: { navigation.isShowingSettings = true }
                )
            }
        }
        .navigationTitle(conversation.title.isEmpty ? String(localized: "New Chat") : conversation.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Model selection

    private var currentSelection: ModelSelection? {
        let ownSelection = conversation.providerID.flatMap { providerID in
            conversation.modelID.map { ModelSelection(providerID: providerID, modelID: $0) }
        }
        return ModelSelection.resolve(
            preferred: [ownSelection, DefaultModel.selection(providerID: defaultProviderID, modelID: defaultModelID)],
            available: providers.map { (providerID: $0.id, modelIDs: $0.modelIDs) }
        )
    }

    private func select(_ selection: ModelSelection) {
        conversation.providerID = selection.providerID
        conversation.modelID = selection.modelID
        defaultProviderID = selection.providerID.uuidString
        defaultModelID = selection.modelID
    }

    private func resolvedModel() -> (provider: Provider, model: String)? {
        guard let selection = currentSelection,
              let provider = providers.first(where: { $0.id == selection.providerID })
        else { return nil }
        return (provider, selection.modelID)
    }

    // MARK: - Actions

    private func send() {
        let text = conversation.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let (provider, model) = resolvedModel() else {
            navigation.isShowingSettings = true
            return
        }
        clearDraft()
        engine.send(text, in: conversation, using: provider, model: model)
    }

    /// Empties the input field.
    ///
    /// SwiftUI's text field can skip a clear after an input method commits text
    /// without changing it (picking an English word on the Pinyin keyboard,
    /// confirming kana as typed): it still believes the field is empty, so the
    /// old text stays on screen and comes back with the next keystroke.
    /// Changing the text first and clearing it on the next turn redraws the field.
    private func clearDraft() {
        conversation.draft = " "
        Task { conversation.draft = "" }
    }

    private func regenerate(_ message: Message) {
        guard let (provider, model) = resolvedModel() else {
            navigation.isShowingSettings = true
            return
        }
        engine.regenerate(message, in: conversation, using: provider, model: model)
    }
}

private struct EmptyChatView: View {
    let hasProviders: Bool
    let onAddProvider: () -> Void

    var body: some View {
        if hasProviders {
            ContentUnavailableView(
                "Start the Conversation",
                systemImage: "sparkles",
                description: Text("Your message goes to the model shown below.")
            )
        } else {
            ContentUnavailableView {
                Label("Connect a Model", systemImage: "key")
            } description: {
                Text("Add an OpenAI-compatible provider to start chatting.")
            } actions: {
                Button("Add Provider", action: onAddProvider)
                    .buttonStyle(.glassProminent)
            }
        }
    }
}

#Preview {
    NavigationStack {
        ChatView(conversation: PreviewData.sampleConversation)
    }
    .previewEnvironment()
}
