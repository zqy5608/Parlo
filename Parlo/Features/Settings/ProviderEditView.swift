import ParloKit
import SwiftData
import SwiftUI

/// Adds a provider (when `provider` is nil) or edits one. Changes apply on Save.
struct ProviderEditView: View {
    let provider: Provider?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var baseURL = ""
    @State private var apiKey = ""
    @State private var modelIDs: [String] = []
    @State private var newModelID = ""
    @State private var fetchedModels: FetchedModels?
    @State private var isFetching = false
    @State private var errorMessage: String?
    @State private var isConfirmingDelete = false
    @State private var hasLoaded = false

    private var parsedBaseURL: URL? { ProviderEndpoint.baseURL(from: baseURL) }

    var body: some View {
        Form {
            Section {
                // A form text field shows its title only while empty, so label each row.
                Group {
                    LabeledContent("Name") {
                        TextField("Name", text: $name, prompt: Text("Optional"))
                    }
                    LabeledContent("Base URL") {
                        TextField("Base URL", text: $baseURL, prompt: Text(verbatim: "https://api.openai.com/v1"))
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    LabeledContent("API Key") {
                        SecureField("API Key", text: $apiKey, prompt: Text("Optional"))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
                .multilineTextAlignment(.trailing)
            } footer: {
                if !baseURL.isEmpty && parsedBaseURL == nil {
                    Text("Enter a full URL that starts with https:// or http://.")
                        .foregroundStyle(.red)
                }
            }

            Section {
                ForEach(modelIDs, id: \.self) { modelID in
                    Text(verbatim: modelID)
                }
                .onDelete { modelIDs.remove(atOffsets: $0) }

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
                    .disabled(parsedBaseURL == nil)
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
            Text("Its API key is removed from this device. Chats keep their messages.")
        }
    }

    private var trimmedNewModelID: String {
        newModelID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func load() {
        guard !hasLoaded else { return }
        hasLoaded = true
        guard let provider else { return }
        name = provider.name
        baseURL = provider.baseURL
        modelIDs = provider.modelIDs
        do {
            apiKey = try KeychainStore.value(for: provider.keychainAccount) ?? ""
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
        do {
            let endpoint = ProviderEndpoint(baseURL: url, apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines))
            let ids = try await OpenAICompatibleClient(endpoint: endpoint).models()
            fetchedModels = FetchedModels(ids: ids)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func save() {
        guard let url = parsedBaseURL else { return }
        let target = provider ?? Provider(name: "", baseURL: "")
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        target.name = trimmedName.isEmpty ? (url.host() ?? baseURL) : trimmedName
        target.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        target.modelIDs = modelIDs
        do {
            try KeychainStore.setValue(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), for: target.keychainAccount)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        if provider == nil { modelContext.insert(target) }
        dismiss()
    }

    private func deleteProvider() {
        guard let provider else { return }
        try? KeychainStore.removeValue(for: provider.keychainAccount)
        modelContext.delete(provider)
        dismiss()
    }
}

/// Model IDs returned by one fetch, presented as a sheet.
private struct FetchedModels: Identifiable {
    let id = UUID()
    let ids: [String]
}

#Preview {
    NavigationStack {
        ProviderEditView(provider: nil)
    }
    .previewEnvironment()
}
