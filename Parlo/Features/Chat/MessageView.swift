import SwiftData
import SwiftUI
import Textual
@preconcurrency import Translation
import UIKit

/// What can be done with a message; a nil action is not offered.
struct MessageActions {
    var regenerate: (() -> Void)?
    var edit: (() -> Void)?
    var delete: (() -> Void)?
    var branch: (() -> Void)?
    var showPreviousVersion: (() -> Void)?
    var showNextVersion: (() -> Void)?
}

/// User messages sit in a bubble on the trailing edge; assistant messages use
/// the full width without a bubble so long answers stay readable.
struct MessageView: View {
    let message: Message
    let isStreaming: Bool
    var versionIndex = 0
    var versionCount = 1
    /// False when the reply continues the one above after tool calls.
    var showsModel = true
    var actions = MessageActions()

    var body: some View {
        switch message.role {
        case .user:
            UserMessageView(message: message, versionIndex: versionIndex, versionCount: versionCount, actions: actions)
        case .assistant, .system:
            AssistantMessageView(
                message: message,
                isStreaming: isStreaming,
                showsModel: showsModel,
                versionIndex: versionIndex,
                versionCount: versionCount,
                actions: actions
            )
        }
    }
}

private struct UserMessageView: View {
    let message: Message
    let versionIndex: Int
    let versionCount: Int
    let actions: MessageActions

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            let attachments = message.attachments.ordered
            if !attachments.isEmpty {
                MessageAttachmentList(attachments: attachments, alignment: .trailing)
                    .padding(.leading, 48)
            }
            if !message.content.isEmpty {
                HStack {
                    Spacer(minLength: 48)
                    Text(message.content)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.tint.opacity(0.15), in: .rect(cornerRadius: 20))
                        .contextMenu {
                            Button("Copy", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = message.content
                            }
                            MessageMenuItems(actions: actions)
                        }
                }
            } else {
                Menu {
                    MessageMenuItems(actions: actions)
                } label: {
                    Label("More", systemImage: "ellipsis")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 24, minHeight: 24)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
            if versionCount > 1 {
                VersionSwitcher(index: versionIndex, count: versionCount, actions: actions)
            }
        }
    }
}

private struct AssistantMessageView: View {
    let message: Message
    let isStreaming: Bool
    let showsModel: Bool
    let versionIndex: Int
    let versionCount: Int
    let actions: MessageActions

    @Environment(\.modelContext) private var modelContext
    @State private var translationConfiguration: TranslationSession.Configuration?
    @State private var isTranslating = false
    @State private var translationError: String?
    private var speech: SpeechPlayer { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsModel, let modelID = message.modelID {
                Text(verbatim: modelID)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !message.reasoning.isEmpty {
                ReasoningView(text: message.reasoning, isThinking: isStreaming && message.content.isEmpty)
            }

            let toolCalls = message.toolCalls
            if !message.content.isEmpty {
                StructuredText(markdown: message.content, syntaxExtensions: [.math])
                    .textual.textSelection(.enabled)
            } else if isStreaming && message.reasoning.isEmpty && toolCalls.isEmpty {
                ProgressView()
                    .controlSize(.small)
            }

            if !toolCalls.isEmpty {
                ToolCallList(records: toolCalls)
            }

            let attachments = message.attachments.ordered
            if !attachments.isEmpty {
                MessageAttachmentList(attachments: attachments, isGenerated: true)
            }

            if isTranslating || message.translation != nil || translationError != nil {
                TranslationSection(
                    translation: message.translation,
                    isTranslating: isTranslating,
                    error: translationError,
                    onHide: {
                        message.translation = nil
                        translationError = nil
                    }
                )
            }

            if let errorMessage = message.errorMessage {
                ErrorNotice(message: errorMessage, onRetry: actions.regenerate)
            }

            if !isStreaming && (!message.content.isEmpty || !message.attachments.isEmpty || versionCount > 1) {
                HStack(spacing: 16) {
                    if versionCount > 1 {
                        VersionSwitcher(index: versionIndex, count: versionCount, actions: actions)
                    }
                    Button("Copy", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = message.content
                    }
                    if let regenerate = actions.regenerate {
                        Button("Regenerate", systemImage: "arrow.clockwise", action: regenerate)
                    }
                    if !message.content.isEmpty {
                        Button {
                            speech.toggle(message.content, id: message.id, context: modelContext)
                        } label: {
                            if speech.isSpeaking(message.id) {
                                Label("Stop Reading", systemImage: "stop.circle")
                            } else {
                                Label("Read Aloud", systemImage: "speaker.wave.2")
                            }
                        }
                    }
                    Menu {
                        if !message.content.isEmpty {
                            Button("Translate", systemImage: "translate", action: translate)
                                .disabled(isTranslating)
                        }
                        MessageMenuItems(actions: actions)
                    } label: {
                        Label("More", systemImage: "ellipsis")
                            .frame(minWidth: 24, minHeight: 24)
                    }
                    Spacer()
                    if message.outputTokens > 0 {
                        TokenCount(message: message)
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .translationTask(translationConfiguration) { session in
            do {
                let response = try await session.translate(message.content)
                message.translation = response.targetText
            } catch {
                translationError = error.localizedDescription
            }
            isTranslating = false
        }
    }

    private func translate() {
        translationError = nil
        isTranslating = true
        let target = MediaSettings.translationTarget
        switch MediaSettings.translationEngine {
        case .system:
            if translationConfiguration?.target == target {
                translationConfiguration?.invalidate()
            } else {
                translationConfiguration = TranslationSession.Configuration(source: nil, target: target)
            }
        case .model:
            let text = message.content
            Task {
                do {
                    message.translation = try await ModelTranslator.translate(text, to: target, context: modelContext)
                } catch {
                    translationError = error.localizedDescription
                }
                isTranslating = false
            }
        }
    }
}

/// A reply's translation, under the reply.
private struct TranslationSection: View {
    let translation: String?
    let isTranslating: Bool
    let error: String?
    let onHide: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Translation", systemImage: "translate")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                if isTranslating {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Hide Translation", systemImage: "xmark", action: onHide)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                }
            }
            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
            } else if let translation {
                StructuredText(markdown: translation, syntaxExtensions: [.math])
                    .textual.textSelection(.enabled)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14))
    }
}

/// Actions shared by the context menu of user messages and the More menu of replies.
private struct MessageMenuItems: View {
    let actions: MessageActions

    var body: some View {
        if let edit = actions.edit {
            Button("Edit", systemImage: "pencil", action: edit)
        }
        if let branch = actions.branch {
            Button("Branch to New Chat", systemImage: "arrow.triangle.branch", action: branch)
        }
        if let delete = actions.delete {
            Button("Delete", systemImage: "trash", role: .destructive, action: delete)
        }
    }
}

/// `‹ 2/3 ›` for messages that have several versions.
private struct VersionSwitcher: View {
    let index: Int
    let count: Int
    let actions: MessageActions

    var body: some View {
        HStack(spacing: 4) {
            Button("Previous Version", systemImage: "chevron.left") { actions.showPreviousVersion?() }
                .disabled(actions.showPreviousVersion == nil)
            Text(verbatim: "\(index + 1)/\(count)")
                .font(.caption.monospacedDigit())
            Button("Next Version", systemImage: "chevron.right") { actions.showNextVersion?() }
                .disabled(actions.showNextVersion == nil)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .imageScale(.small)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Version \(index + 1) of \(count)"))
    }
}

private struct TokenCount: View {
    let message: Message

    var body: some View {
        Text("\(message.inputTokens.formatted(.number.notation(.compactName))) in · \(message.outputTokens.formatted(.number.notation(.compactName))) out",
             comment: "Token usage of a reply: input and output token counts")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.tertiary)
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
