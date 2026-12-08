import SwiftUI

/// Lets the person pick which of a provider's models appear in the model menu.
struct ModelPickerSheet: View {
    let available: [String]
    @Binding var selected: [String]

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List(matchingModels, id: \.self) { modelID in
                Button {
                    toggle(modelID)
                } label: {
                    HStack {
                        // A list button tints its label; Color.primary opts the name out.
                        Text(verbatim: modelID)
                            .foregroundStyle(Color.primary)
                        Spacer()
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                            .opacity(selected.contains(modelID) ? 1 : 0)
                    }
                }
                .accessibilityAddTraits(selected.contains(modelID) ? .isSelected : [])
            }
            .overlay {
                if matchingModels.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .searchable(text: $query, prompt: Text("Search Models"))
            .navigationTitle("Choose Models")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    /// Cheap enough to compute per render: a provider lists at most a few hundred models.
    private var matchingModels: [String] {
        guard !query.isEmpty else { return available }
        return available.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private func toggle(_ modelID: String) {
        if let index = selected.firstIndex(of: modelID) {
            selected.remove(at: index)
        } else {
            selected.append(modelID)
        }
    }
}
