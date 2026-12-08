import Foundation

/// The recent chats the widgets show. The app writes it to the shared folder
/// whenever the list changes; widgets can't open the app's database.
nonisolated struct WidgetSnapshot: Codable, Equatable, Sendable {
    struct Chat: Codable, Equatable, Identifiable, Sendable {
        var id: UUID
        var title: String
        var emoji: String
        var updatedAt: Date
    }

    var chats: [Chat] = []

    static let widgetKind = "RecentChats"
    static let fileURL = AppGroup.containerURL.appending(path: "widget-snapshot.json")

    static func load(from url: URL = fileURL) -> WidgetSnapshot {
        guard let data = try? Data(contentsOf: url) else { return WidgetSnapshot() }
        return (try? JSONDecoder().decode(WidgetSnapshot.self, from: data)) ?? WidgetSnapshot()
    }

    func save(to url: URL = fileURL) throws {
        // The default date encoding round-trips exactly, so an unchanged list
        // compares equal and isn't written again.
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
