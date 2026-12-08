import ParloKit
import SwiftUI

/// The first step of adding a provider: pick a known one or start blank.
struct AddProviderView: View {
    var body: some View {
        List {
            Section {
                ForEach(ProviderPreset.cloud) { preset in
                    presetLink(preset)
                }
            } header: {
                Text("Cloud")
            }

            Section {
                ForEach(ProviderPreset.local) { preset in
                    presetLink(preset)
                }
                presetLink(.onDevice)
            } header: {
                Text("On This Device or Network")
            }

            Section {
                NavigationLink(value: SettingsRoute.newProvider(.custom)) {
                    Label {
                        Text("Custom Provider")
                    } icon: {
                        ProviderAvatar(name: "", kind: .openAIChat)
                    }
                }
            } footer: {
                Text("Connect any server that speaks one of the supported APIs, such as a proxy or a self-hosted model.")
            }
        }
        .navigationTitle("Add Provider")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func presetLink(_ preset: ProviderPreset) -> some View {
        NavigationLink(value: SettingsRoute.newProvider(preset)) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: preset.name)
                    Text(preset.kind.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                ProviderAvatar(name: preset.name, kind: preset.kind)
            }
        }
    }
}

/// A round monogram for a provider; the on-device model gets a symbol.
struct ProviderAvatar: View {
    let name: String
    let kind: ProviderKind

    var body: some View {
        ZStack {
            Circle().fill(color.gradient)
            if kind == .appleOnDevice {
                Image(systemName: "apple.intelligence")
                    .font(.system(size: 13, weight: .semibold))
            } else if let initial = name.first {
                Text(String(initial).uppercased())
                    .font(.system(size: 13, weight: .bold, design: .rounded))
            } else {
                Image(systemName: "server.rack")
                    .font(.system(size: 11, weight: .semibold))
            }
        }
        .foregroundStyle(.white)
        .frame(width: 26, height: 26)
        .accessibilityHidden(true)
    }

    private var color: Color {
        if kind == .appleOnDevice { return .indigo }
        let palette: [Color] = [.blue, .purple, .orange, .teal, .pink, .green, .red, .cyan, .brown, .mint]
        // A stable hash: String.hashValue changes between launches.
        let sum = name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return palette[sum % palette.count]
    }
}

#Preview {
    NavigationStack {
        AddProviderView()
    }
    .previewEnvironment()
}
