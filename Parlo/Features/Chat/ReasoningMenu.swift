import ParloKit
import SwiftUI

/// Picks how hard a reasoning model thinks for one chat.
struct ReasoningMenu: View {
    @Binding var effort: ReasoningEffort?

    var body: some View {
        Menu {
            Picker("Reasoning", selection: $effort) {
                Text("Default").tag(ReasoningEffort?.none)
                ForEach(ReasoningEffort.allCases, id: \.self) { level in
                    Text(level.displayName).tag(Optional(level))
                }
            }
        } label: {
            Label {
                Text(effort?.displayName ?? String(localized: "Reasoning"))
            } icon: {
                Image(systemName: effort == .off ? "brain" : "brain.fill")
            }
            .labelStyle(.iconOnly)
            .font(.subheadline)
            .padding(8)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .tint(effort == nil || effort == .off ? nil : Color.accentColor)
        .accessibilityLabel("Reasoning")
        .accessibilityValue(effort?.displayName ?? String(localized: "Default"))
    }
}

extension ReasoningEffort {
    var displayName: String {
        switch self {
        case .off: String(localized: "Off", comment: "Reasoning effort: no thinking")
        case .low: String(localized: "Low", comment: "Reasoning effort")
        case .medium: String(localized: "Medium", comment: "Reasoning effort")
        case .high: String(localized: "High", comment: "Reasoning effort")
        }
    }
}
