import ParloKit
import SwiftData
import SwiftUI

/// Adds a provider (when `provider` is nil, starting from `preset`) or edits
/// one. Changes apply on Save.
struct ProviderEditView: View {
    let provider: Provider?
    var preset: ProviderPreset? = nil
    /// Called after saving or deleting instead of dismissing, so the
    /// settings stack can return to its root.
    var onFinish: (() -> Void)? = nil

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var kind: ProviderKind = .openAIChat
    @State private var baseURL = ""
    @State private var apiKeys: [String] = []
    @State private var modelIDs: [String] = []
    @State private var newModelID = ""
    @State private var headers: [HeaderField] = []
    @State private var extraBody = ""
    @State private var backgroundResponses = false
    @State private var fetchedModels: FetchedModels?
    @State private var isFetching = false
    @State private var errorMessage: String?
    @State private var isConfirmingDelete = false
    @State private var hasLoaded = false

    private var parsedBaseURL: URL? { ProviderEndpoint.baseURL(from: baseURL) }
    private var isRemote: Bool { kind.isRemote }
    private var keyPage: URL? { preset?.keyPage }

    /// Nil when the extra body is empty or a JSON object, else the problem.
    private var extraBodyProblem: String? {
        let text = extraBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard let value = try? JSONValue(parsing: text) else { return String(localized: "Not valid JSON.") }
        return value.objectValue == nil ? String(localized: "Enter a JSON object, such as {\"key\": \"value\"}.") : nil
    }

    private var canSave: Bool {
        isRemote ? parsedBaseURL != nil && extraBodyProblem == nil : true
    }

    var body: some View {
        Form {
            if isRemote {
                connectionSection
                keysSection
            } else {
                onDeviceSection
            }
            if isRemote {
                modelsSection
                if kind == .openAIResponses { backgroundSection }
                headersSection
                extraBodySection
            }
            if provider != nil {
                Section {
                    Button("Delete Provider", role: .destructive) {
                        isConfirmingDelete = true
                    }
                }
            }
        }
        .navigationTitle(provider == nil ? String(localized: "Add Provider") : String(localized: "Edit Provider"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save)
                    .disabled(!canSave)
            }
        }
        .onAppear(perform: load)
        .sheet(item: $fetchedModels) { fetched in
            ModelPickerSheet(available: fetched.ids, selected: $modelIDs)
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
        .confirmationDialog("Delete this provider?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
            Button("Delete Provider", role: .destructive, action: deleteProvider)
        } message: {
            Text("Its API keys are removed from this device. Chats keep their messages.")
        }
    }

    // MARK: - Sections

    private var connectionSection: some View {
        Section {
            // A form text field shows its title only while empty, so label each row.
            LabeledContent("Name") {
                TextField("Name", text: $name, prompt: Text("Optional"))
                    .multilineTextAlignment(.trailing)
            }
            Picker("API Type", selection: $kind) {
                ForEach(ProviderKind.allCases.filter(\.isRemote)) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }
            LabeledContent("Base URL") {
                TextField("Base URL", text: $baseURL, prompt: Text(verbatim: kind.defaultBaseURL))
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
            }
        } footer: {
            if !baseURL.isEmpty && parsedBaseURL == nil {
                Text("Enter a full URL that starts with https:// or http://.")
                    .foregroundStyle(.red)
            }
        }
    }

    private var keysSection: some View {
        Section {
            ForEach($apiKeys.indices, id: \.self) { index in
                SecureField("API Key", text: $apiKeys[index], prompt: Text("Paste a key"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .onDelete { apiKeys.remove(atOffsets: $0) }
            Button("Add Key", systemImage: "plus") {
                apiKeys.append("")
            }
            if let keyPage {
                Link(destination: keyPage) {
                    Label("Get an API Key", systemImage: "arrow.up.right.square")
                }
            }
        } header: {
            Text("API Keys")
        } footer: {
            if preset?.isLocal == true {
                Text("Servers on your own network usually need no key.")
            } else {
                Text("With several keys, requests take turns, and a key that is rejected or rate limited is skipped. Keys are stored in the Keychain.")
            }
        }
    }

    private var onDeviceSection: some View {
        Section {
            LabeledContent("Model", value: "Apple Intelligence")
            if let reason = OnDeviceModelClient.localizedUnavailableReason {
                Label(reason, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else {
                Label("Ready", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        } footer: {
            Text("Runs on this device: free, private and available offline. It has a small context window, so long chats send only recent messages.")
        }
    }

    private var modelsSection: some View {
        Section {
            ForEach(modelIDs, id: \.self) { modelID in
                Text(verbatim: modelID)
            }
            .onDelete { modelIDs.remove(atOffsets: $0) }
            .onMove { modelIDs.move(fromOffsets: $0, toOffset: $1) }

            HStack {
                TextField("Model ID", text: $newModelID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(addModel)
                Button("Add", action: addModel)
                    .disabled(trimmedNewModelID.isEmpty)
            }

            Button {
                Task { await fetchModels() }
            } label: {
                HStack {
                    Label("Fetch Models", systemImage: "arrow.down.circle")
                    if isFetching {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(parsedBaseURL == nil || isFetching)
        } header: {
            Text("Models")
        } footer: {
            Text("Fetch the list from the server and pick models, or add model IDs by hand.")
        }
    }

    private var headersSection: some View {
        Section {
            ForEach($headers) { $header in
                HStack {
                    TextField("Name", text: $header.name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Divider()
                    TextField("Value", text: $header.value)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .onDelete { headers.remove(atOffsets: $0) }
            Button("Add Header", systemImage: "plus") {
                headers.append(HeaderField(name: "", value: ""))
            }
        } header: {
            Text("Custom Headers")
        } footer: {
            Text("Sent with every request. A header with the same name as one Parlo sets replaces it.")
        }
    }

    private var backgroundSection: some View {
        Section {
            Toggle("Background Mode", isOn: $backgroundResponses)
        } footer: {
            Text("The server finishes each reply even if Parlo closes or loses its connection, and Parlo picks it up when you come back. The server has to store these replies, so this doesn’t work with zero data retention or with servers that lack background mode.")
        }
    }

    private var extraBodySection: some View {
        Section {
            TextField("Extra Body", text: $extraBody, prompt: Text(verbatim: #"{"key": "value"}"#), axis: .vertical)
                .font(.system(.callout, design: .monospaced))
                .lineLimit(3...12)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } header: {
            Text("Extra Body")
        } footer: {
            if let extraBodyProblem {
                Text(extraBodyProblem).foregroundStyle(.red)
            } else {
                Text("A JSON object merged into every chat request. Set a field to null to remove one Parlo sends.")
            }
        }
    }

    // MARK: - Actions

    private var trimmedNewModelID: String {
        newModelID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func load() {
        guard !hasLoaded else { return }
        hasLoaded = true
        guard let provider else {
            if let preset {
                name = preset.name
                kind = preset.kind
                baseURL = preset.baseURL
            }
            apiKeys = isRemote && preset?.isLocal != true ? [""] : []
            return
        }
        name = provider.name
        kind = provider.kind
        baseURL = provider.baseURL
        modelIDs = provider.modelIDs
        headers = provider.headerFields
        extraBody = provider.extraBodyJSON
        backgroundResponses = provider.backgroundResponses
        do {
            apiKeys = try provider.apiKeys()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func addModel() {
        let modelID = trimmedNewModelID
        guard !modelID.isEmpty else { return }
        if !modelIDs.contains(modelID) { modelIDs.append(modelID) }
        newModelID = ""
    }

    private func fetchModels() async {
        guard let url = parsedBaseURL else { return }
        isFetching = true
        defer { isFetching = false }
        let key = apiKeys.lazy.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""
        let draft = Provider(name: name, kind: kind, baseURL: baseURL)
        draft.headerFields = headers
        let endpoint = draft.endpoint(apiKey: key) ?? ProviderEndpoint(baseURL: url, apiKey: key)
        do {
            let ids = try await ModelClients.make(kind: kind, endpoint: endpoint).models()
            fetchedModels = FetchedModels(ids: ids)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func save() {
        let target = provider ?? Provider(name: "", kind: kind, baseURL: "")
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        target.kind = kind
        if isRemote {
            target.name = trimmedName.isEmpty ? (parsedBaseURL?.host() ?? baseURL) : trimmedName
            target.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            target.modelIDs = modelIDs
            target.headerFields = headers.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
            target.extraBodyJSON = extraBody.trimmingCharacters(in: .whitespacesAndNewlines)
            target.backgroundResponses = backgroundResponses
        } else {
            target.name = trimmedName.isEmpty ? "Apple Intelligence" : trimmedName
            target.baseURL = ""
            target.modelIDs = [OnDeviceModelClient.modelID]
        }
        do {
            try target.setAPIKeys(isRemote ? apiKeys : [])
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        if provider == nil { modelContext.insert(target) }
        finish()
    }

    private func deleteProvider() {
        guard let provider else { return }
        try? KeychainStore.removeValue(for: provider.keychainAccount)
        modelContext.delete(provider)
        finish()
    }

    private func finish() {
        if let onFinish { onFinish() } else { dismiss() }
    }
}

/// Model IDs returned by one fetch, presented as a sheet.
private struct FetchedModels: Identifiable {
    let id = UUID()
    let ids: [String]
}

#Preview {
    NavigationStack {
        ProviderEditView(provider: nil, preset: ProviderPreset.cloud[1])
    }
    .previewEnvironment()
}
