import AppIntents
import Observation

/// Opens Parlo on a new chat. Built into the app and the widget extension so
/// the Control Center control can run it; it always runs in the app.
nonisolated struct NewChatIntent: AppIntent {
    static let title: LocalizedStringResource = "New Chat"
    static let description = IntentDescription("Opens Parlo on a new, empty chat.")
    static var supportedModes: IntentModes { .foreground }

    @MainActor
    func perform() async throws -> some IntentResult {
        LinkRouter.shared.pending = .newChat
        return .result()
    }
}

/// Hands links from App Intents to the app's windows. The window that sees a
/// link first opens it and clears it.
@Observable
final class LinkRouter {
    static let shared = LinkRouter()

    var pending: ParloLink?
}
