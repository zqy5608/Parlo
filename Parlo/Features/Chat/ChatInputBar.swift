import SwiftUI

struct ChatInputBar<Accessory: View>: View {
    @Binding var text: String
    let isBusy: Bool
    /// False when no model is available to send to.
    let canSend: Bool
    let onSend: () -> Void
    let onStop: () -> Void
    @ViewBuilder let accessory: Accessory

    private var hasText: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Message", text: $text, axis: .vertical)
                .lineLimit(1...8)
                .padding(.horizontal, 16)
                .padding(.top, 14)

            HStack(spacing: 8) {
                accessory
                Spacer(minLength: 0)
                if isBusy {
                    Button("Stop", systemImage: "stop.fill", action: onStop)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                } else {
                    Button("Send", systemImage: "arrow.up", action: onSend)
                        .labelStyle(.iconOnly)
                        .fontWeight(.semibold)
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.circle)
                        .disabled(!hasText || !canSend)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
        .frame(maxWidth: ChatView.readableWidth)
        .padding(.horizontal)
        .padding(.bottom, 8)
    }
}

#Preview {
    @Previewable @State var text = ""
    VStack {
        Spacer()
        ChatInputBar(text: $text, isBusy: false, canSend: true, onSend: {}, onStop: {}) {
            Text(verbatim: "gpt-test")
        }
    }
}
