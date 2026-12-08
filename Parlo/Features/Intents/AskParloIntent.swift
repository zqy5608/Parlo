import AppIntents
import SwiftData

/// Sends a question to the default model in a new chat and returns the reply,
/// so Siri can read it out and shortcuts can use it. The chat stays in Parlo.
struct AskParloIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Parlo"
    static let description = IntentDescription("Asks your default model a question in a new chat and gives you the reply.")
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @Parameter(title: "Question", inputOptions: String.IntentInputOptions(multiline: true), requestValueDialog: "What do you want to ask?")
    var question: String

    @Dependency private var engine: ChatEngine

    static var parameterSummary: some ParameterSummary {
        Summary("Ask Parlo \(\.$question)")
    }

    @MainActor
    func perform() async throws -> some ReturnsValue<String> & ProvidesDialog {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw $question.needsValueError("What do you want to ask?") }
        let context = ParloStore.container.mainContext
        let assistant = Assistant.defaultAssistant(in: context)
        guard let choice = ModelChoice.forNewChat(with: assistant, in: context) else { throw AskParloError.noModel }

        let conversation = Conversation()
        context.insert(conversation)
        engine.send(text, in: conversation, using: choice)

        guard await engine.waitForReply(in: conversation) else {
            // A tool call needs the person's OK, which only the app can ask for.
            guard systemContext.currentMode.canContinueInForeground else {
                throw needsToContinueInForegroundError("Parlo needs your OK to use a tool. Open the chat to continue.")
            }
            try await continueInForeground("Parlo needs your OK to use a tool.", alwaysConfirm: false)
            LinkRouter.shared.pending = .chat(conversation.id)
            return .result(value: "", dialog: "Approve the tool in the chat to get your answer.")
        }

        let reply = conversation.visibleMessages.last
        if let error = reply?.errorMessage, !error.isEmpty { throw AskParloError.failed(error) }
        let answer = reply?.role == .assistant ? reply?.content ?? "" : ""
        guard !answer.isEmpty else {
            return .result(value: "", dialog: "The reply is in your new chat in Parlo.")
        }
        return .result(value: answer, dialog: "\(answer)")
    }
}

nonisolated enum AskParloError: Error, CustomLocalizedStringResourceConvertible {
    case noModel
    case failed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noModel: "Add a provider in Parlo’s Settings first."
        case let .failed(message): "The model couldn’t answer: \(message)"
        }
    }
}

/// The phrases Siri and Spotlight offer without any setup.
nonisolated struct ParloShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskParloIntent(),
            phrases: ["Ask \(.applicationName)", "Ask \(.applicationName) a question"],
            shortTitle: "Ask Parlo",
            systemImageName: "bubble.left.and.text.bubble.right"
        )
        AppShortcut(
            intent: NewChatIntent(),
            phrases: ["New chat in \(.applicationName)", "Start a \(.applicationName) chat"],
            shortTitle: "New Chat",
            systemImageName: "square.and.pencil"
        )
        AppShortcut(
            intent: OpenConversationIntent(),
            phrases: ["Open \(\.$target) in \(.applicationName)", "Open a \(.applicationName) chat"],
            shortTitle: "Open Chat",
            systemImageName: "bubble.left.and.bubble.right"
        )
    }
}
