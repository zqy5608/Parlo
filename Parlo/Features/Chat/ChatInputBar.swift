import SwiftUI

struct ChatInputBar<Attachments: View, Accessory: View>: View {
    @Binding var text: String
    let isBusy: Bool
    /// False when no model is available to send to.
    let canSend: Bool
    /// Files wait in the bar, so a message can be only files.
    var hasAttachments = false
    var voiceState: VoiceInput.State = .idle
    var voiceLevel: Double = 0
    let onSend: () -> Void
    let onStop: () -> Void
    /// Starts or finishes voice input; nil hides the microphone.
    var onVoice: (() -> Void)?
    var onCancelVoice: () -> Void = {}
    @ViewBuilder let attachments: Attachments
    @ViewBuilder let accessory: Accessory

    private var hasText: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            attachments

            if voiceState == .idle {
                TextField("Message", text: $text, axis: .vertical)
                    .lineLimit(1...8)
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
            } else {
                VoiceStatus(state: voiceState, level: voiceLevel, onCancel: onCancelVoice)
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
            }

            HStack(spacing: 8) {
                accessory
                Spacer(minLength: 0)
                trailingButton
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
        .frame(maxWidth: ChatView.readableWidth)
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    @ViewBuilder private var trailingButton: some View {
        if isBusy {
            Button("Stop", systemImage: "stop.fill", action: onStop)
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
        } else if voiceState == .recording {
            Button("Finish Recording", systemImage: "checkmark", action: { onVoice?() })
                .labelStyle(.iconOnly)
                .fontWeight(.semibold)
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
        } else if voiceState == .transcribing {
            ProgressView()
                .frame(width: 44, height: 44)
        } else if !hasText, !hasAttachments, let onVoice {
            Button("Voice Input", systemImage: "mic", action: onVoice)
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
        } else {
            Button("Send", systemImage: "arrow.up", action: onSend)
                .labelStyle(.iconOnly)
                .fontWeight(.semibold)
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .disabled((!hasText && !hasAttachments) || !canSend)
        }
    }
}

/// Shown in place of the text field while recording or transcribing.
private struct VoiceStatus: View {
    let state: VoiceInput.State
    let level: Double
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if state == .recording {
                Image(systemName: "waveform")
                    .symbolEffect(.variableColor.iterative, isActive: true)
                    .foregroundStyle(.red)
                ProgressView(value: level)
                    .tint(.red)
                    .frame(maxWidth: 160)
                Text("Listening…")
                    .foregroundStyle(.secondary)
            } else {
                Text("Transcribing…")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if state == .recording {
                Button("Cancel", role: .cancel, action: onCancel)
                    .font(.callout)
            }
        }
        .frame(minHeight: 22)
    }
}

#Preview {
    @Previewable @State var text = ""
    VStack {
        Spacer()
        ChatInputBar(text: $text, isBusy: false, canSend: true, onSend: {}, onStop: {}, onVoice: {}) {
            EmptyView()
        } accessory: {
            Text(verbatim: "gpt-test")
        }
    }
}
