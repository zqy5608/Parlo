import SwiftData
import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Provider.createdAt) private var providers: [Provider]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(providers) { provider in
                        NavigationLink {
                            ProviderEditView(provider: provider)
                        } label: {
                            ProviderRow(provider: provider)
                        }
                    }
                    NavigationLink {
                        ProviderEditView(provider: nil)
                    } label: {
                        Label("Add Provider", systemImage: "plus")
                    }
                } header: {
                    Text("Providers")
                } footer: {
                    Text("Any service that supports the OpenAI Chat Completions API works, including servers you run yourself.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct ProviderRow: View {
    let provider: Provider

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(provider.name)
            Text("\(provider.modelIDs.count) models", comment: "Number of models enabled for a provider")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

#Preview {
    SettingsView()
        .previewEnvironment()
}
