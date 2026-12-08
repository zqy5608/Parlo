import SwiftUI

/// Inserts a saved phrase into the input bar.
struct QuickPhraseMenu: View {
    let phrases: [QuickPhrase]
    let onInsert: (QuickPhrase) -> Void

    var body: some View {
        Menu {
            ForEach(phrases) { phrase in
                Button {
                    onInsert(phrase)
                } label: {
                    Text(verbatim: phrase.title.isEmpty ? phrase.content : phrase.title)
                    if !phrase.title.isEmpty {
                        Text(verbatim: phrase.content)
                    }
                }
            }
        } label: {
            Label("Quick Phrases", systemImage: "text.bubble")
                .labelStyle(.iconOnly)
                .font(.subheadline)
                .padding(8)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
    }
}
