import SwiftData
import SwiftUI

@main
struct ParloApp: App {
    @State private var engine = ChatEngine()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(engine)
        }
        .modelContainer(for: [Conversation.self, Message.self, Provider.self])
    }
}
