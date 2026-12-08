import ParloKit
import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    @Bindable var conversation: Conversation
    /// Opens another conversation, such as a branch made from this one.
    var onOpenConversation: (Conversation) -> Void = { _ in }

    @Environment(ChatEngine.self) private var engine
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Provider.createdAt) private var providers: [Provider]
    @Query(sort: [SortDescriptor(\Assistant.sortIndex), SortDescriptor(\Assistant.createdAt)]) private var assistants: [Assistant]
    @Query(sort: [SortDescriptor(\QuickPhrase.sortIndex), SortDescriptor(\QuickPhrase.createdAt)]) private var quickPhrases: [QuickPhrase]
    @Query private var messages: [Message]
    @Query(sort: \MCPServer.createdAt) private var mcpServers: [MCPServer]
    @Query(sort: [SortDescriptor(\PromptInstruction.sortIndex), SortDescriptor(\PromptInstruction.createdAt)]) private var instructions: [PromptInstruction]
    @AppStorage(DefaultModel.providerIDKey) private var defaultProviderID = ""
    @AppStorage(DefaultModel.modelIDKey) private var defaultModelID = ""

    @State private var editingMessage: Message?
    @State private var errorMessage: String?
    @State private var voiceInput = VoiceInput()
    @State private var isPickingPhotos = false
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var isPickingFiles = false
    @State private var isTakingPhoto = false
    @State private var importCount = 0
    /// Whether the transcript keeps the end of the reply in view as it grows.
    /// Scrolling away from the bottom stops this; scrolling back or sending
    /// starts it again.
    @State private var isFollowingReply = true
    @State private var isScrollingByHand = false

    /// Widest the transcript and input bar grow, so lines stay readable on
    /// wide windows such as an open iPhone Duo or an iPad.
    static let readableWidth: CGFloat = 760

    init(conversation: Conversation, onOpenConversation: @escaping (Conversation) -> Void = { _ in }) {
        self.conversation = conversation
        self.onOpenConversation = onOpenConversation
        let id = conversation.id
        _messages = Query(filter: #Predicate<Message> { $0.conversation?.id == id }, sort: \.createdAt)
    }

    var body: some View {
        let selection = currentSelection
        let isBusy = engine.isBusy(conversation)
        let tree = MessageTree(messages.map(\.treeNode))
        let path = Conversation.visiblePath(of: messages, leaf: conversation.currentLeafID)
        let lastAssistantID = path.last(where: { $0.role == .assistant })?.id

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(Array(path.enumerated()), id: \.element.id) { index, message in
                        let versions = tree.siblings(of: message.id)
                        MessageView(
                            message: message,
                            isStreaming: engine.streamingMessageIDs.contains(message.id),
                            versionIndex: versions.firstIndex(of: message.id) ?? 0,
                            versionCount: versions.count,
                            showsModel: index == 0 || path[index - 1].role != .assistant,
                            actions: actions(for: message, versions: versions, isBusy: isBusy, isLastReply: message.id == lastAssistantID)
                        )
                        if message.id == conversation.summarizedThroughID, !conversation.summary.isEmpty {
                            SummaryDivider(summary: conversation.summary) {
                                conversation.summary = ""
                                conversation.summarizedThroughID = nil
                            }
                        }
                    }
                }
                .frame(maxWidth: Self.readableWidth)
                .padding([.horizontal, .top])
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .scrollDismissesKeyboard(.interactively)
            .onScrollPhaseChange { _, phase in
                isScrollingByHand = phase == .tracking || phase == .interacting || phase == .decelerating
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.bounds.height - geometry.contentInsets.bottom
                    >= geometry.contentSize.height - 40
            } action: { _, isAtBottom in
                if isScrollingByHand { isFollowingReply = isAtBottom }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
                // The size-change anchor alone loses the bottom when rows
                // change height in the same update, as a tool card does when
                // its approval buttons appear or go away.
                guard isFollowingReply, !isScrollingByHand, let lastID = path.last?.id else { return }
                proxy.scrollTo(lastID, anchor: .bottom)
            }
            .onChange(of: path.last?.id) { _, lastID in
                // New rows enter the lazy stack with estimated heights, and
                // keeping the estimated bottom in view can leave the transcript
                // blank until they are measured. Scrolling to the row itself
                // measures it first. The last row ends the content (the gap above
                // the input bar is the inset's spacing), so this lands exactly at
                // the bottom.
                guard let lastID else { return }
                isFollowingReply = true
                proxy.scrollTo(lastID, anchor: .bottom)
            }
        }
        .overlay {
            if path.isEmpty {
                EmptyChatView(hasProviders: !providers.isEmpty, assistant: assistant) {
                    navigation.isShowingSettings = true
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 16) {
            let draftAttachments = conversation.draftAttachments.ordered
            ChatInputBar(
                text: $conversation.draft,
                isBusy: isBusy,
                canSend: selection != nil,
                hasAttachments: !draftAttachments.isEmpty,
                voiceState: voiceInput.state,
                voiceLevel: voiceInput.level,
                onSend: send,
                onStop: { engine.stop(conversation) },
                onVoice: toggleVoiceInput,
                onCancelVoice: { voiceInput.cancel() }
            ) {
                if !draftAttachments.isEmpty || importCount > 0 {
                    DraftAttachmentStrip(
                        attachments: draftAttachments,
                        isImporting: importCount > 0,
                        onRemove: { modelContext.delete($0) },
                        onRecognizeText: toggleSendsAsText
                    )
                }
            } accessory: {
                AttachMenu(
                    onPhotos: { isPickingPhotos = true },
                    onCamera: { isTakingPhoto = true },
                    onFiles: { isPickingFiles = true }
                )
                ModelMenu(
                    providers: providers,
                    selection: selection,
                    onSelect: select,
                    onManage: { navigation.isShowingSettings = true }
                )
                if selectedProvider?.kind.supportsReasoningEffort ?? false {
                    ReasoningMenu(effort: $conversation.reasoningEffort)
                }
                // The on-device model takes no tools, but instructions still apply.
                let offersTools = selectedProvider?.kind != .appleOnDevice
                if offersTools || !instructions.isEmpty {
                    ToolsMenu(
                        enabled: enabledToolGroups,
                        servers: mcpServers.filter(\.isEnabled),
                        offersTools: offersTools,
                        instructions: instructions,
                        enabledInstructions: $conversation.instructionIDs,
                        onManage: { navigation.isShowingSettings = true }
                    )
                }
                let phrases = quickPhrases.filter { $0.assistantID == nil || $0.assistantID == assistant.id }
                if !phrases.isEmpty {
                    QuickPhraseMenu(phrases: phrases) { phrase in
                        insert(phrase.content)
                    }
                }
            }
        }
        .navigationTitle(conversation.title.isEmpty ? String(localized: "New Chat") : conversation.title)
        .navigationSubtitle(Text(verbatim: "\(assistant.emoji) \(assistant.name)"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                chatMenu(path: path, isBusy: isBusy)
            }
        }
        .photosPicker(isPresented: $isPickingPhotos, selection: $photoSelection, maxSelectionCount: 10, matching: .images)
        .onChange(of: photoSelection) { _, items in
            guard !items.isEmpty else { return }
            photoSelection = []
            importPhotos(items)
        }
        .fileImporter(isPresented: $isPickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case let .success(urls): importFiles(urls)
            case let .failure(error): errorMessage = error.localizedDescription
            }
        }
        .fullScreenCover(isPresented: $isTakingPhoto) {
            CameraPicker { image in
                guard let data = image.jpegData(compressionQuality: 0.9) else { return }
                importData(data, filename: "photo.jpg", type: .jpeg)
            }
            .ignoresSafeArea()
        }
        .sheet(item: $editingMessage) { message in
            EditMessageSheet(text: message.content) { text in
                guard let choice = resolvedChoice() else { return }
                engine.edit(message, to: text, in: conversation, using: choice)
            }
        }
        .alert(
            "Something Went Wrong",
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }),
            presenting: errorMessage
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    // MARK: - Toolbar

    private var enabledToolGroups: Binding<Set<ToolGroup>> {
        Binding(
            get: { ToolCatalog.enabledGroups(for: conversation, assistant: assistant, servers: mcpServers) },
            set: { conversation.toolGroupsRaw = ToolGroup.encodeSet($0) }
        )
    }

    private func chatMenu(path: [Message], isBusy: Bool) -> some View {
        Menu {
            Picker(selection: assistantBinding) {
                ForEach(assistants) { assistant in
                    Text(verbatim: "\(assistant.emoji) \(assistant.name)").tag(assistant.id)
                }
            } label: {
                Label("Assistant", systemImage: "person.crop.circle")
            }
            .pickerStyle(.menu)

            Section {
                Button("Compress Context", systemImage: "rectangle.compress.vertical") {
                    compress()
                }
                .disabled(isBusy || path.filter { $0.role == .user }.count < 2)
                if !conversation.summary.isEmpty {
                    Button("Remove Summary", systemImage: "rectangle.expand.vertical") {
                        conversation.summary = ""
                        conversation.summarizedThroughID = nil
                    }
                }
            }
            Section {
                Button(conversation.isPinned ? "Unpin" : "Pin", systemImage: conversation.isPinned ? "pin.slash" : "pin") {
                    conversation.isPinned.toggle()
                }
            }
        } label: {
            Label("More", systemImage: engine.compressingConversationIDs.contains(conversation.id) ? "hourglass" : "ellipsis")
        }
    }

    private var assistantBinding: Binding<UUID> {
        Binding(
            get: { assistant.id },
            set: { id in conversation.assistantID = id == Assistant.defaultID ? nil : id }
        )
    }

    // MARK: - Model selection

    private var assistant: Assistant {
        assistants.first { $0.id == (conversation.assistantID ?? Assistant.defaultID) }
            ?? assistants.first { $0.isDefault }
            ?? Assistant.defaultAssistant(in: modelContext)
    }

    private var currentSelection: ModelSelection? {
        let ownSelection = conversation.providerID.flatMap { providerID in
            conversation.modelID.map { ModelSelection(providerID: providerID, modelID: $0) }
        }
        return ModelSelection.resolve(
            preferred: [ownSelection, assistant.defaultModel, DefaultModel.selection(providerID: defaultProviderID, modelID: defaultModelID)],
            available: providers.map { (providerID: $0.id, modelIDs: $0.modelIDs) }
        )
    }

    private var selectedProvider: Provider? {
        currentSelection.flatMap { selection in providers.first { $0.id == selection.providerID } }
    }

    private func select(_ selection: ModelSelection) {
        conversation.providerID = selection.providerID
        conversation.modelID = selection.modelID
        defaultProviderID = selection.providerID.uuidString
        defaultModelID = selection.modelID
    }

    private func resolvedChoice() -> ModelChoice? {
        guard let selection = currentSelection, let provider = selectedProvider else {
            navigation.isShowingSettings = true
            return nil
        }
        return ModelChoice(provider: provider, model: selection.modelID)
    }

    // MARK: - Actions

    private func actions(for message: Message, versions: [UUID], isBusy: Bool, isLastReply: Bool) -> MessageActions {
        var actions = MessageActions()
        let index = versions.firstIndex(of: message.id) ?? 0
        if !isBusy {
            if index > 0 { actions.showPreviousVersion = { showVersion(versions[index - 1]) } }
            if index < versions.count - 1 { actions.showNextVersion = { showVersion(versions[index + 1]) } }
            actions.delete = { engine.delete(message, in: conversation) }
            actions.branch = { branch(from: message) }
            switch message.role {
            case .user:
                actions.edit = { editingMessage = message }
            case .assistant where isLastReply:
                actions.regenerate = {
                    guard let choice = resolvedChoice() else { return }
                    engine.regenerate(message, in: conversation, using: choice)
                }
            default:
                break
            }
        }
        return actions
    }

    private func showVersion(_ id: UUID) {
        guard let message = messages.first(where: { $0.id == id }) else { return }
        engine.showVersion(message, in: conversation)
    }

    private func send() {
        let text = conversation.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !conversation.draftAttachments.isEmpty, importCount == 0, let choice = resolvedChoice() else { return }
        clearDraft()
        engine.send(text, in: conversation, using: choice)
    }

    // MARK: - Attachments

    private func importPhotos(_ items: [PhotosPickerItem]) {
        for (index, item) in items.enumerated() {
            importCount += 1
            Task {
                defer { importCount -= 1 }
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else { return }
                    let type = item.supportedContentTypes.first { $0.conforms(to: .image) } ?? .jpeg
                    let name = "photo-\(index + 1).\(type.preferredFilenameExtension ?? "jpg")"
                    let file = try await AttachmentImporter.prepare(data, filename: name, type: type)
                    addDraftAttachment(file)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func importFiles(_ urls: [URL]) {
        for url in urls {
            importCount += 1
            Task {
                defer { importCount -= 1 }
                do {
                    addDraftAttachment(try await AttachmentImporter.importFile(at: url))
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func importData(_ data: Data, filename: String, type: UTType) {
        importCount += 1
        Task {
            defer { importCount -= 1 }
            do {
                addDraftAttachment(try await AttachmentImporter.prepare(data, filename: filename, type: type))
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func addDraftAttachment(_ file: ImportedFile) {
        let attachment = MessageAttachment(filename: file.filename, mimeType: file.mimeType, data: file.data, extractedText: file.extractedText)
        modelContext.insert(attachment)
        attachment.draftConversation = conversation
    }

    /// Sends an image's recognized text instead of the image, for models
    /// that can't see images, or switches back.
    private func toggleSendsAsText(_ attachment: MessageAttachment) {
        if attachment.sendsAsText {
            attachment.sendsAsText = false
            return
        }
        let data = attachment.data
        importCount += 1
        Task {
            defer { importCount -= 1 }
            do {
                let text = try await AttachmentImporter.recognizeText(in: data)
                guard !text.isEmpty else {
                    errorMessage = String(localized: "No text found in this image.")
                    return
                }
                attachment.extractedText = text
                attachment.sendsAsText = true
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Voice input

    private func toggleVoiceInput() {
        Task {
            do {
                switch voiceInput.state {
                case .idle:
                    try await voiceInput.start()
                case .recording:
                    let text = try await voiceInput.finish(context: modelContext)
                    if !text.isEmpty { insert(text) }
                case .transcribing:
                    break
                }
            } catch {
                voiceInput.cancel()
                errorMessage = error.localizedDescription
            }
        }
    }

    private func insert(_ text: String) {
        let draft = conversation.draft
        conversation.draft = draft.isEmpty || draft.hasSuffix("\n") || draft.hasSuffix(" ") ? draft + text : draft + " " + text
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

    private func compress() {
        guard let choice = resolvedChoice() else { return }
        Task {
            do {
                try await engine.compressContext(of: conversation, using: choice)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Copies the chat up to `message` into a new conversation and opens it.
    private func branch(from message: Message) {
        let path = Conversation.visiblePath(of: messages, leaf: conversation.currentLeafID)
        guard let end = path.firstIndex(where: { $0.id == message.id }) else { return }
        let copy = Conversation(title: String(localized: "\(conversation.title) (Branch)", comment: "Title of a chat copied from another; the argument is the original title"))
        copy.assistantID = conversation.assistantID
        copy.providerID = conversation.providerID
        copy.modelID = conversation.modelID
        copy.reasoningEffortRaw = conversation.reasoningEffortRaw
        copy.toolGroupsRaw = conversation.toolGroupsRaw
        copy.instructionIDsRaw = conversation.instructionIDsRaw
        modelContext.insert(copy)
        var parentID: UUID?
        for original in path[...end] {
            let duplicate = original.duplicate(in: copy)
            duplicate.parentID = parentID
            modelContext.insert(duplicate)
            parentID = duplicate.id
        }
        copy.currentLeafID = parentID
        onOpenConversation(copy)
    }
}

/// Shown where older messages were folded into a summary.
private struct SummaryDivider: View {
    let summary: String
    let onRemove: () -> Void

    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            Text(summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
            Button("Remove Summary", systemImage: "rectangle.expand.vertical", role: .destructive, action: onRemove)
                .font(.callout)
                .padding(.top, 4)
        } label: {
            Label("Earlier messages are summarized", systemImage: "rectangle.compress.vertical")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14))
    }
}

private struct EmptyChatView: View {
    let hasProviders: Bool
    let assistant: Assistant
    let onAddProvider: () -> Void

    var body: some View {
        if hasProviders {
            ContentUnavailableView {
                Label {
                    Text(verbatim: assistant.name)
                } icon: {
                    Text(verbatim: assistant.emoji)
                }
            } description: {
                Text("Your message goes to the model shown below.")
            }
        } else {
            ContentUnavailableView {
                Label("Connect a Model", systemImage: "key")
            } description: {
                Text("Add a provider such as OpenAI, Anthropic or Gemini to start chatting.")
            } actions: {
                Button("Add Provider", action: onAddProvider)
                    .buttonStyle(.glassProminent)
            }
        }
    }
}

private struct EditMessageSheet: View {
    @State var text: String
    let onSend: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .padding(.horizontal)
                .navigationTitle("Edit Message")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Send") {
                            onSend(text.trimmingCharacters(in: .whitespacesAndNewlines))
                            dismiss()
                        }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }
}

extension Message {
    /// A copy for another conversation, with a new identity.
    func duplicate(in conversation: Conversation) -> Message {
        let copy = Message(role: role, content: content, modelID: modelID, createdAt: createdAt, conversation: conversation)
        copy.reasoning = reasoning
        copy.errorMessage = errorMessage
        copy.providerID = providerID
        copy.inputTokens = inputTokens
        copy.outputTokens = outputTokens
        copy.cachedInputTokens = cachedInputTokens
        copy.reasoningTokens = reasoningTokens
        copy.toolCallsJSON = toolCallsJSON
        copy.reasoningSignature = reasoningSignature
        copy.translation = translation
        for attachment in attachments.ordered {
            let duplicate = attachment.duplicate()
            modelContext?.insert(duplicate)
            duplicate.message = copy
        }
        return copy
    }
}

#Preview {
    NavigationStack {
        ChatView(conversation: PreviewData.sampleConversation)
    }
    .previewEnvironment()
}
