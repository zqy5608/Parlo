import ParloKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Memory

struct MemorySettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(ChatEngine.self) private var engine
    @Query(sort: \MemoryEntry.createdAt, order: .reverse) private var memories: [MemoryEntry]
    @AppStorage(MemorySettings.autoExtractKey) private var autoExtract = true
    @State private var editing: MemoryEntry?
    @State private var isTidying = false
    @State private var errorMessage: String?
    @State private var isConfirmingDeleteAll = false

    var body: some View {
        List {
            Section {
                Toggle("Learn from Chats", isOn: $autoExtract)
            } footer: {
                Text("In chats with Memory switched on in the tools menu, the model sees these memories and can save new ones. With Learn from Chats on, it also looks for facts worth keeping after each reply.")
            }

            Section {
                if memories.isEmpty {
                    Text("No memories yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(memories) { memory in
                    Button {
                        editing = memory
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: memory.content)
                                .foregroundStyle(Color.primary)
                            Text(memory.updatedAt, format: .relative(presentation: .named))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { offsets in
                    for index in offsets { modelContext.delete(memories[index]) }
                }
            } header: {
                Text("Memories")
            }

            if memories.count > 1 {
                Section {
                    Button {
                        tidy()
                    } label: {
                        HStack {
                            Text("Tidy Up")
                            if isTidying {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isTidying)
                    Button("Delete All Memories", role: .destructive) {
                        isConfirmingDeleteAll = true
                    }
                } footer: {
                    Text("Tidy Up asks your default model to merge repeated memories and remove outdated ones.")
                }
            }
        }
        .navigationTitle("Memory")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add Memory", systemImage: "plus") {
                    let memory = MemoryEntry(content: "")
                    modelContext.insert(memory)
                    editing = memory
                }
            }
        }
        .sheet(item: $editing, onDismiss: removeEmpty) { memory in
            MemoryEditor(memory: memory)
        }
        .confirmationDialog("Delete all memories?", isPresented: $isConfirmingDeleteAll, titleVisibility: .visible) {
            Button("Delete All Memories", role: .destructive) {
                for memory in memories { modelContext.delete(memory) }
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

    private func removeEmpty() {
        for memory in memories where memory.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            modelContext.delete(memory)
        }
    }

    private func tidy() {
        guard let choice = DefaultModel.choice(in: modelContext) else {
            errorMessage = String(localized: "Choose a model in a chat first. Tidy Up uses the model new chats start with.")
            return
        }
        isTidying = true
        Task {
            defer { isTidying = false }
            do {
                _ = try await engine.tidyMemories(using: choice, in: modelContext)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct MemoryEditor: View {
    @Bindable var memory: MemoryEntry
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Memory", text: $memory.content, prompt: Text("Something to remember about you"), axis: .vertical)
                    .lineLimit(3...10)
            }
            .navigationTitle("Memory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        memory.updatedAt = .now
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - World Books

struct WorldBookListView: View {
    @Binding var path: [SettingsRoute]
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\WorldBook.sortIndex), SortDescriptor(\WorldBook.createdAt)]) private var books: [WorldBook]
    @State private var isImporting = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            ForEach(books) { book in
                NavigationLink(value: SettingsRoute.editWorldBook(book)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: book.name.isEmpty ? String(localized: "Untitled") : book.name)
                        Text("\(book.entries.count) entries", comment: "Number of entries in a world book")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .opacity(book.isEnabled ? 1 : 0.5)
                }
            }
            .onDelete { offsets in
                for index in offsets { modelContext.delete(books[index]) }
            }
            .onMove { source, destination in
                var ordered = books
                ordered.move(fromOffsets: source, toOffset: destination)
                for (index, book) in ordered.enumerated() { book.sortIndex = index }
            }
        }
        .overlay {
            if books.isEmpty {
                ContentUnavailableView {
                    Label("No World Books", systemImage: "books.vertical")
                } description: {
                    Text("A world book holds background, such as places and characters. An entry is added to the prompt when one of its keywords comes up in the chat.")
                }
            }
        }
        .navigationTitle("World Books")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("Add World Book", systemImage: "plus") {
                    Button("New World Book", systemImage: "square.and.pencil") {
                        let book = WorldBook(name: String(localized: "New World Book"))
                        book.sortIndex = (books.map(\.sortIndex).max() ?? 0) + 1
                        modelContext.insert(book)
                        path.append(.editWorldBook(book))
                    }
                    Button("Import JSON…", systemImage: "square.and.arrow.down") {
                        isImporting = true
                    }
                }
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.json]) { result in
            importBook(result)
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

    private func importBook(_ result: Result<URL, any Error>) {
        do {
            let url = try result.get()
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let text = try String(contentsOf: url, encoding: .utf8)
            guard let imported = LoreImport.entries(fromJSON: text) else {
                errorMessage = String(localized: "This file doesn’t contain world book entries.")
                return
            }
            let book = WorldBook(name: imported.name ?? url.deletingPathExtension().lastPathComponent)
            book.entries = imported.entries
            book.sortIndex = (books.map(\.sortIndex).max() ?? 0) + 1
            modelContext.insert(book)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct WorldBookEditView: View {
    @Bindable var book: WorldBook
    @Query(sort: [SortDescriptor(\Assistant.sortIndex), SortDescriptor(\Assistant.createdAt)]) private var assistants: [Assistant]
    @State private var editingEntry: LoreEntry?

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $book.name)
                Toggle("Enabled", isOn: $book.isEnabled)
                Picker("Assistant", selection: $book.assistantID) {
                    Text("All Assistants").tag(UUID?.none)
                    ForEach(assistants) { assistant in
                        Text(verbatim: "\(assistant.emoji) \(assistant.name)").tag(Optional(assistant.id))
                    }
                }
                Stepper(value: $book.scanDepth, in: 1...50) {
                    Text("Search the last \(book.scanDepth) messages", comment: "How many recent messages a world book searches for keywords")
                }
            } footer: {
                Text("Entries are added when a keyword appears in the recent messages. Latin keywords match whole words; others match anywhere.")
            }

            Section("Entries") {
                ForEach(book.entries) { entry in
                    Button {
                        editingEntry = entry
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: entry.title.isEmpty ? entry.content : entry.title)
                                .foregroundStyle(Color.primary)
                                .lineLimit(1)
                            Text(verbatim: entry.isConstant ? String(localized: "Always included") : entry.keywords.joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .opacity(entry.isEnabled ? 1 : 0.5)
                    }
                }
                .onDelete { offsets in
                    book.entries.remove(atOffsets: offsets)
                }
                .onMove { source, destination in
                    book.entries.move(fromOffsets: source, toOffset: destination)
                }
                Button("Add Entry", systemImage: "plus") {
                    editingEntry = LoreEntry()
                }
            }
        }
        .navigationTitle(book.name.isEmpty ? String(localized: "World Book") : book.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editingEntry) { entry in
            LoreEntryEditor(entry: entry) { saved in
                var entries = book.entries
                if let index = entries.firstIndex(where: { $0.id == saved.id }) {
                    entries[index] = saved
                } else {
                    entries.append(saved)
                }
                book.entries = entries
            }
        }
    }
}

private struct LoreEntryEditor: View {
    @State var entry: LoreEntry
    let onSave: (LoreEntry) -> Void
    @State private var keywords = ""
    @Environment(\.dismiss) private var dismiss

    init(entry: LoreEntry, onSave: @escaping (LoreEntry) -> Void) {
        _entry = State(initialValue: entry)
        _keywords = State(initialValue: entry.keywords.joined(separator: ", "))
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $entry.title, prompt: Text("Optional"))
                    TextField("Keywords", text: $keywords, prompt: Text("Separated by commas"))
                        .textInputAutocapitalization(.never)
                        .disabled(entry.isConstant)
                }
                Section("Content") {
                    TextField("Content", text: $entry.content, prompt: Text("Background the model should know"), axis: .vertical)
                        .lineLimit(5...20)
                }
                Section {
                    Toggle("Enabled", isOn: $entry.isEnabled)
                    Toggle("Always Include", isOn: $entry.isConstant)
                    Toggle("Match Case", isOn: $entry.isCaseSensitive)
                } footer: {
                    Text("Entries that are always included don’t need keywords.")
                }
            }
            .navigationTitle("Entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        entry.keywords = LoreEntry.keywords(fromList: keywords)
                        onSave(entry)
                        dismiss()
                    }
                    .disabled(entry.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

// MARK: - Instructions

struct InstructionListView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\PromptInstruction.sortIndex), SortDescriptor(\PromptInstruction.createdAt)]) private var instructions: [PromptInstruction]
    @State private var editing: PromptInstruction?

    var body: some View {
        List {
            ForEach(instructions) { instruction in
                Button {
                    editing = instruction
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: instruction.title.isEmpty ? String(localized: "Untitled") : instruction.title)
                            .foregroundStyle(Color.primary)
                        Text(verbatim: instruction.content)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
            .onDelete { offsets in
                for index in offsets { modelContext.delete(instructions[index]) }
            }
            .onMove { source, destination in
                var ordered = instructions
                ordered.move(fromOffsets: source, toOffset: destination)
                for (index, instruction) in ordered.enumerated() { instruction.sortIndex = index }
            }
        }
        .overlay {
            if instructions.isEmpty {
                ContentUnavailableView(
                    "No Instructions",
                    systemImage: "text.quote",
                    description: Text("Save instructions you use often, such as “Explain like a patient tutor”, and switch them on for a chat from the tools menu.")
                )
            }
        }
        .navigationTitle("Instructions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add Instruction", systemImage: "plus") {
                    let instruction = PromptInstruction(title: "", content: "")
                    instruction.sortIndex = (instructions.map(\.sortIndex).max() ?? 0) + 1
                    modelContext.insert(instruction)
                    editing = instruction
                }
            }
        }
        .sheet(item: $editing, onDismiss: removeEmpty) { instruction in
            InstructionEditor(instruction: instruction)
        }
    }

    private func removeEmpty() {
        for instruction in instructions where instruction.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            modelContext.delete(instruction)
        }
    }
}

private struct InstructionEditor: View {
    @Bindable var instruction: PromptInstruction
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $instruction.title, prompt: Text("Shown in the tools menu"))
                TextField("Instruction", text: $instruction.content, prompt: Text("Added to the system prompt when switched on"), axis: .vertical)
                    .lineLimit(4...16)
            }
            .navigationTitle("Instruction")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if instruction.title.trimmingCharacters(in: .whitespaces).isEmpty {
                            instruction.title = String(instruction.content.prefix(30))
                        }
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - Skills

struct SkillListView: View {
    @State private var skills: [InstalledSkill] = []
    @State private var editing: SkillDraft?
    @State private var isImporting = false
    @State private var errorMessage: String?
    /// Bumped to re-read enabled states after a toggle.
    @State private var revision = 0

    var body: some View {
        List {
            Section {
                ForEach(skills) { skill in
                    HStack {
                        Button {
                            editing = SkillDraft(skill: skill)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: skill.name)
                                    .foregroundStyle(Color.primary)
                                Text(verbatim: skill.document.description)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        Toggle("Enabled", isOn: Binding(
                            get: { _ = revision; return skill.isEnabled },
                            set: { SkillStore.setEnabled($0, for: skill); revision += 1 }
                        ))
                        .labelsHidden()
                    }
                }
                .onDelete { offsets in
                    for index in offsets { SkillStore.delete(skills[index]) }
                    reload()
                }
            } footer: {
                if !skills.isEmpty {
                    Text("In chats with Skills switched on in the tools menu, the model sees each enabled skill’s name and description and loads its instructions when a task needs them.")
                }
            }
        }
        .overlay {
            if skills.isEmpty {
                ContentUnavailableView {
                    Label("No Skills", systemImage: "wand.and.stars")
                } description: {
                    Text("A skill is a SKILL.md file with instructions for a kind of task, and any files it uses. Import a skill folder or write one here.")
                }
            }
        }
        .navigationTitle("Skills")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("Add Skill", systemImage: "plus") {
                    Button("New Skill", systemImage: "square.and.pencil") {
                        editing = SkillDraft(skill: nil)
                    }
                    Button("Import…", systemImage: "square.and.arrow.down") {
                        isImporting = true
                    }
                }
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.folder, .plainText, UTType(filenameExtension: "md") ?? .plainText]) { result in
            do {
                try SkillStore.install(from: result.get())
                reload()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        .sheet(item: $editing, onDismiss: reload) { draft in
            SkillEditor(draft: draft)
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
        .onAppear(perform: reload)
    }

    private func reload() {
        skills = SkillStore.all()
    }
}

/// A skill being written or edited.
struct SkillDraft: Identifiable {
    let id = UUID()
    let skill: InstalledSkill?
}

private struct SkillEditor: View {
    let draft: SkillDraft
    @State private var document: SkillDocument
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    init(draft: SkillDraft) {
        self.draft = draft
        _document = State(initialValue: draft.skill?.document ?? SkillDocument(name: "", description: "", body: ""))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $document.name, prompt: Text(verbatim: "trip-planner"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Description", text: $document.description, prompt: Text("What it does and when to use it"), axis: .vertical)
                        .lineLimit(2...5)
                } footer: {
                    Text("The model decides when to use a skill from its description.")
                }
                Section("Instructions") {
                    TextField("Instructions", text: $document.body, prompt: Text("Steps the model follows, in Markdown"), axis: .vertical)
                        .lineLimit(8...30)
                        .font(.body.monospaced())
                }
                if let files = draft.skill?.files, !files.isEmpty {
                    Section("Files") {
                        ForEach(files, id: \.self) { file in
                            Label { Text(verbatim: file) } icon: { Image(systemName: "doc") }
                        }
                    }
                }
            }
            .navigationTitle(draft.skill == nil ? String(localized: "New Skill") : document.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do {
                            try SkillStore.save(document, replacing: draft.skill)
                            dismiss()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    .disabled(document.name.trimmingCharacters(in: .whitespaces).isEmpty || document.description.trimmingCharacters(in: .whitespaces).isEmpty)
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
    }
}
