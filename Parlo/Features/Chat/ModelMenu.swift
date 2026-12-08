import SwiftUI

/// The model picker in the input bar, grouped by provider.
struct ModelMenu: View {
    let providers: [Provider]
    let selection: ModelSelection?
    let onSelect: (ModelSelection) -> Void
    let onManage: () -> Void

    var body: some View {
        Menu {
            ForEach(providers) { provider in
                Section(provider.name) {
                    ForEach(provider.modelIDs, id: \.self) { modelID in
                        let option = ModelSelection(providerID: provider.id, modelID: modelID)
                        Button {
                            onSelect(option)
                        } label: {
                            if option == selection {
                                Label(modelID, systemImage: "checkmark")
                            } else {
                                Text(verbatim: modelID)
                            }
                        }
                    }
                }
            }
            Divider()
            Button("Manage Providers…", systemImage: "gearshape", action: onManage)
        } label: {
            HStack(spacing: 4) {
                if let selection {
                    Text(verbatim: selection.modelID)
                } else {
                    Text("Choose Model")
                }
                Image(systemName: "chevron.up.chevron.down")
                    .imageScale(.small)
            }
            .font(.subheadline)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .buttonStyle(.glass)
    }
}
