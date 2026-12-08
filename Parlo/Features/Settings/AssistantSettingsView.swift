import ParloKit
import SwiftData
import SwiftUI

/// The assistants, in the order they appear in menus.
struct AssistantListView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\Assistant.sortIndex), SortDescriptor(\Assistant.createdAt)]) private var assistants: [Assistant]
    @Binding var path: [SettingsRoute]

    var body: some View {
        List {
            ForEach(assistants) { assistant in
                NavigationLink(value: SettingsRoute.editAssistant(assistant)) {
                    HStack(spacing: 12) {
                        Text(verbatim: assistant.emoji).font(.title2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: assistant.name)
                            if !assistant.systemPrompt.isEmpty {
                                Text(verbatim: assistant.systemPrompt)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                .deleteDisabled(assistant.isDefault)
            }
            .onDelete { offsets in
                for index in offsets where !assistants[index].isDefault {
                    delete(assistants[index])
                }
            }
            .onMove(perform: move)
        }
        .navigationTitle("Assistants")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add Assistant", systemImage: "plus", action: add)
            }
            ToolbarItem(placement: .secondaryAction) {
                EditButton()
            }
        }
    }

    private func add() {
        let assistant = Assistant(name: String(localized: "New Assistant"), emoji: "🤖")
        assistant.sortIndex = (assistants.map(\.sortIndex).max() ?? 0) + 1
        modelContext.insert(assistant)
        path.append(.editAssistant(assistant))
    }

    private func move(from source: IndexSet, to destination: Int) {
        var ordered = assistants
        ordered.move(fromOffsets: source, toOffset: destination)
        for (index, assistant) in ordered.enumerated() {
            assistant.sortIndex = index
        }
    }

    private func delete(_ assistant: Assistant) {
        AssistantDeletion.delete(assistant, in: modelContext)
    }
}

enum AssistantDeletion {
    /// Deletes an assistant; its chats and phrases move to the default assistant.
    static func delete(_ assistant: Assistant, in context: ModelContext) {
        guard !assistant.isDefault else { return }
        let id: UUID? = assistant.id
        for conversation in (try? context.fetch(FetchDescriptor<Conversation>(predicate: #Predicate { $0.assistantID == id }))) ?? [] {
            conversation.assistantID = nil
        }
        for phrase in (try? context.fetch(FetchDescriptor<QuickPhrase>(predicate: #Predicate { $0.assistantID == id }))) ?? [] {
            context.delete(phrase)
        }
        context.delete(assistant)
    }
}

/// Edits an assistant in place; changes apply as you make them.
struct AssistantEditView: View {
    @Bindable var assistant: Assistant
    let onDeleted: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Provider.createdAt) private var providers: [Provider]
    @State private var isConfirmingDelete = false

    private static let contextLimits = [0, 4, 10, 20, 50, 100]

    var body: some View {
        Form {
            Section {
                LabeledContent("Emoji") {
                    TextField("Emoji", text: emojiBinding)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Name") {
                    TextField("Name", text: $assistant.name)
                        .multilineTextAlignment(.trailing)
                }
            }

            Section {
                TextField("System Prompt", text: $assistant.systemPrompt, prompt: Text("You are a helpful assistant."), axis: .vertical)
                    .lineLimit(4...20)
            } header: {
                Text("System Prompt")
            } footer: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Placeholders filled in when sending:")
                    ForEach(PromptVariables.all, id: \.token) { variable in
                        Text("\(Text(verbatim: variable.token).monospaced()) \(Text(variable.description))")
                    }
                }
            }

            Section {
                Picker("Model", selection: modelBinding) {
                    Text("App Default").tag(ModelSelection?.none)
                    ForEach(providers) { provider in
                        Section(provider.name) {
                            ForEach(provider.modelIDs, id: \.self) { modelID in
                                Text(verbatim: modelID).tag(Optional(ModelSelection(providerID: provider.id, modelID: modelID)))
                            }
                        }
                    }
                }
                Picker("Reasoning", selection: $assistant.reasoningEffort) {
                    Text("Default").tag(ReasoningEffort?.none)
                    ForEach(ReasoningEffort.allCases, id: \.self) { level in
                        Text(level.displayName).tag(Optional(level))
                    }
                }
                Picker("Context", selection: $assistant.contextMessageLimit) {
                    ForEach(Self.contextLimits, id: \.self) { limit in
                        if limit == 0 {
                            Text("Whole Chat").tag(limit)
                        } else {
                            Text("Last \(limit) Messages").tag(limit)
                        }
                    }
                }
            } header: {
                Text("Model")
            } footer: {
                Text("New chats with this assistant start with this model. Sending fewer messages keeps long chats fast and cheap.")
            }

            Section {
                OptionalSlider(title: "Temperature", value: $assistant.temperature, range: 0...2, defaultValue: 1)
                OptionalSlider(title: "Top P", value: $assistant.topP, range: 0...1, defaultValue: 1)
                LabeledContent("Max Output Tokens") {
                    TextField("Default", value: $assistant.maxOutputTokens, format: .number, prompt: Text("Default"))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                }
            } header: {
                Text("Sampling")
            } footer: {
                Text("Leave these off to use each provider's default.")
            }

            AssistantToolsSection(assistant: assistant)

            Section {
                NavigationLink(value: SettingsRoute.quickPhrases(assistant.id)) {
                    Label("Quick Phrases", systemImage: "text.bubble")
                }
            }

            if !assistant.isDefault {
                Section {
                    Button("Delete Assistant", role: .destructive) {
                        isConfirmingDelete = true
                    }
                }
            }
        }
        .navigationTitle(assistant.name.isEmpty ? String(localized: "Assistant") : assistant.name)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete this assistant?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
            Button("Delete Assistant", role: .destructive) {
                AssistantDeletion.delete(assistant, in: modelContext)
                onDeleted()
            }
        } message: {
            Text("Its chats move to the default assistant.")
        }
    }

    /// Keeps the emoji to one character.
    private var emojiBinding: Binding<String> {
        Binding(
            get: { assistant.emoji },
            set: { text in
                if let last = text.last { assistant.emoji = String(last) }
            }
        )
    }

    private var modelBinding: Binding<ModelSelection?> {
        Binding(
            get: { assistant.defaultModel },
            set: { selection in
                assistant.providerID = selection?.providerID
                assistant.modelID = selection?.modelID
            }
        )
    }
}

/// A slider that can be switched off, leaving the value nil.
private struct OptionalSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Double?
    let range: ClosedRange<Double>
    let defaultValue: Double

    var body: some View {
        VStack(alignment: .leading) {
            Toggle(isOn: Binding(get: { value != nil }, set: { value = $0 ? defaultValue : nil })) {
                HStack {
                    Text(title)
                    Spacer()
                    if let value {
                        Text(value, format: .number.precision(.fractionLength(2)))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if value != nil {
                Slider(value: Binding(get: { value ?? defaultValue }, set: { value = ($0 * 100).rounded() / 100 }), in: range)
            }
        }
    }
}

/// Quick phrases for every chat (`assistantID` nil) or for one assistant.
struct QuickPhraseListView: View {
    let assistantID: UUID?

    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\QuickPhrase.sortIndex), SortDescriptor(\QuickPhrase.createdAt)]) private var allPhrases: [QuickPhrase]
    @State private var editing: QuickPhrase?

    private var phrases: [QuickPhrase] {
        allPhrases.filter { $0.assistantID == assistantID }
    }

    var body: some View {
        List {
            ForEach(phrases) { phrase in
                Button {
                    editing = phrase
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: phrase.title.isEmpty ? phrase.content : phrase.title)
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                        if !phrase.title.isEmpty {
                            Text(verbatim: phrase.content)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
            }
            .onDelete { offsets in
                for index in offsets { modelContext.delete(phrases[index]) }
            }
            .onMove { source, destination in
                var ordered = phrases
                ordered.move(fromOffsets: source, toOffset: destination)
                for (index, phrase) in ordered.enumerated() { phrase.sortIndex = index }
            }
        }
        .overlay {
            if phrases.isEmpty {
                ContentUnavailableView(
                    "No Quick Phrases",
                    systemImage: "text.bubble",
                    description: Text("Save text you send often and insert it from the input bar.")
                )
            }
        }
        .navigationTitle("Quick Phrases")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add Quick Phrase", systemImage: "plus") {
                    let phrase = QuickPhrase(title: "", content: "", assistantID: assistantID)
                    phrase.sortIndex = (phrases.map(\.sortIndex).max() ?? 0) + 1
                    modelContext.insert(phrase)
                    editing = phrase
                }
            }
        }
        .sheet(item: $editing, onDismiss: removeEmptyPhrases) { phrase in
            QuickPhraseEditor(phrase: phrase)
        }
    }

    private func removeEmptyPhrases() {
        for phrase in phrases where phrase.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            modelContext.delete(phrase)
        }
    }
}

private struct QuickPhraseEditor: View {
    @Bindable var phrase: QuickPhrase
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $phrase.title, prompt: Text("Optional"))
                TextField("Content", text: $phrase.content, prompt: Text("Text to insert"), axis: .vertical)
                    .lineLimit(4...16)
            }
            .navigationTitle("Quick Phrase")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
