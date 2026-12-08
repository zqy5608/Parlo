import SwiftUI
import Textual
import UIKit

/// User messages sit in a bubble on the trailing edge; assistant messages use
/// the full width without a bubble so long answers stay readable.
struct MessageView: View {
    let message: Message
    let isStreaming: Bool
    let canRegenerate: Bool
    let onRegenerate: () -> Void

    var body: some View {
        switch message.role {
        case .user:
            UserMessageView(content: message.content)
        case .assistant, .system:
            AssistantMessageView(
                message: message,
                isStreaming: isStreaming,
                canRegenerate: canRegenerate,
                onRegenerate: onRegenerate
            )
        }
    }
}

private struct UserMessageView: View {
    let content: String

    var body: some View {
        HStack {
            Spacer(minLength: 48)
            Text(content)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.tint.opacity(0.15), in: .rect(cornerRadius: 20))
                .contextMenu {
                    Button("Copy", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = content
                    }
                }
        }
    }
}

private struct AssistantMessageView: View {
    let message: Message
    let isStreaming: Bool
    let canRegenerate: Bool
    let onRegenerate: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let modelID = message.modelID {
                Text(verbatim: modelID)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !message.reasoning.isEmpty {
                ReasoningView(text: message.reasoning, isThinking: isStreaming && message.content.isEmpty)
            }

            if !message.content.isEmpty {
                StructuredText(markdown: message.content, syntaxExtensions: [.math])
                    .textual.textSelection(.enabled)
            } else if isStreaming && message.reasoning.isEmpty {
                ProgressView()
                    .controlSize(.small)
            }

            if let errorMessage = message.errorMessage {
                ErrorNotice(message: errorMessage, onRetry: canRegenerate ? onRegenerate : nil)
            }

            if !isStreaming && !message.content.isEmpty {
                HStack(spacing: 16) {
                    Button("Copy", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = message.content
                    }
                    if canRegenerate {
                        Button("Regenerate", systemImage: "arrow.clockwise", action: onRegenerate)
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ReasoningView: View {
    let text: String
    let isThinking: Bool

    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
        } label: {
            Label(isThinking ? "Thinking…" : "Thought Process", systemImage: "brain")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14))
    }
}

private struct ErrorNotice: View {
    let message: String
    let onRetry: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.red)
                .textSelection(.enabled)
            if let onRetry {
                Button("Retry", systemImage: "arrow.clockwise", action: onRetry)
                    .font(.callout)
                    .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.red.opacity(0.08), in: .rect(cornerRadius: 14))
    }
}
