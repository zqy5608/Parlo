import SwiftData
import SwiftUI
import WidgetKit

/// Keeps the widgets' copy of the recent chats current, and tells Siri when
/// chat titles it can open by name have changed.
struct WidgetSnapshotWriter: ViewModifier {
    @Query(Self.recentChats) private var recent: [Conversation]
    @Query private var assistants: [Assistant]
    @Environment(\.scenePhase) private var scenePhase

    static let chatLimit = 8

    static var recentChats: FetchDescriptor<Conversation> {
        var descriptor = FetchDescriptor<Conversation>(
            predicate: #Predicate { !$0.title.isEmpty },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        descriptor.fetchLimit = chatLimit
        return descriptor
    }

    private var snapshot: WidgetSnapshot {
        let emojis = Dictionary(assistants.map { ($0.id, $0.emoji) }, uniquingKeysWith: { first, _ in first })
        return WidgetSnapshot(chats: recent.map { conversation in
            WidgetSnapshot.Chat(
                id: conversation.id,
                title: conversation.title,
                emoji: emojis[conversation.assistantID ?? Assistant.defaultID] ?? "✨",
                updatedAt: conversation.updatedAt
            )
        })
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: snapshot, initial: true) { _, snapshot in
                Self.publish(snapshot)
            }
            // Repairs the file if something removed or replaced it meanwhile.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Self.publish(snapshot) }
            }
    }

    /// Writes the snapshot if it changed; several windows may call this.
    static func publish(_ snapshot: WidgetSnapshot) {
        guard snapshot != WidgetSnapshot.load() else { return }
        try? snapshot.save()
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.widgetKind)
        ParloShortcuts.updateAppShortcutParameters()
    }
}
