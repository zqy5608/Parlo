import AppIntents
import SwiftData
import SwiftUI

@main
struct ParloApp: App {
    @State private var engine: ChatEngine
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let engine = ChatEngine()
        _engine = State(initialValue: engine)
        // App Intents can run before any window appears, so register here.
        AppDependencyManager.shared.add(dependency: engine)
        DataMaintenance.removeUntouchedChats(in: ParloStore.container.mainContext)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(engine)
        }
        .modelContainer(ParloStore.container)
        .onChange(of: scenePhase) { _, phase in
            BackgroundReplies.shared.sceneDidChange(to: phase, engine: engine)
            // The app may be closed from here on: keep what streamed so far,
            // and where a background response got to.
            if phase == .background { try? ParloStore.container.mainContext.save() }
        }
    }
}

/// Every model the app stores.
enum ParloSchema {
    static let models: [any PersistentModel.Type] = [
        Conversation.self, Message.self, MessageAttachment.self, Provider.self, Assistant.self, QuickPhrase.self, MCPServer.self,
        MemoryEntry.self, WorldBook.self, PromptInstruction.self,
    ]
}

/// The one database the app's windows and its App Intents share.
enum ParloStore {
    static let container: ModelContainer = {
        do {
            return try ModelContainer(for: Schema(ParloSchema.models))
        } catch {
            fatalError("Parlo couldn’t open its database: \(error)")
        }
    }()
}
