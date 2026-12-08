import AppIntents
import SwiftUI
import WidgetKit

@main
struct ParloWidgets: WidgetBundle {
    var body: some Widget {
        RecentChatsWidget()
        NewChatControl()
    }
}

// MARK: - Recent chats

struct RecentChatsEntry: TimelineEntry {
    var date: Date
    var chats: [WidgetSnapshot.Chat]
}

struct RecentChatsProvider: TimelineProvider {
    func placeholder(in context: Context) -> RecentChatsEntry {
        RecentChatsEntry(date: .now, chats: RecentChatsEntry.samples)
    }

    func getSnapshot(in context: Context, completion: @escaping (RecentChatsEntry) -> Void) {
        let chats = WidgetSnapshot.load().chats
        completion(RecentChatsEntry(date: .now, chats: context.isPreview && chats.isEmpty ? RecentChatsEntry.samples : chats))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RecentChatsEntry>) -> Void) {
        // The app reloads the timeline when chats change; there's nothing to
        // refresh on a schedule.
        completion(Timeline(entries: [RecentChatsEntry(date: .now, chats: WidgetSnapshot.load().chats)], policy: .never))
    }
}

extension RecentChatsEntry {
    static var samples: [WidgetSnapshot.Chat] {
        [
            WidgetSnapshot.Chat(id: UUID(), title: String(localized: "Weekend in Hangzhou"), emoji: "✨", updatedAt: .now.addingTimeInterval(-600)),
            WidgetSnapshot.Chat(id: UUID(), title: String(localized: "Fix the login bug"), emoji: "🧑‍💻", updatedAt: .now.addingTimeInterval(-7200)),
            WidgetSnapshot.Chat(id: UUID(), title: String(localized: "Dinner ideas"), emoji: "✨", updatedAt: .now.addingTimeInterval(-86_400)),
        ]
    }
}

struct RecentChatsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.widgetKind, provider: RecentChatsProvider()) { entry in
            RecentChatsView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Recent Chats")
        .description("Pick up a recent chat or start a new one.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct RecentChatsView: View {
    let entry: RecentChatsEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular:
            Image(systemName: "square.and.pencil")
                .font(.title2)
                .widgetAccentable()
                .accessibilityLabel(Text("New Chat"))
                .widgetURL(ParloLink.newChat.url)
        case .accessoryRectangular:
            VStack(alignment: .leading) {
                Text("Parlo")
                    .font(.headline)
                    .widgetAccentable()
                Text(entry.chats.first.map(title) ?? String(localized: "Start a new chat"))
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .widgetURL(entry.chats.first.map { ParloLink.chat($0.id).url } ?? ParloLink.newChat.url)
        case .accessoryInline:
            Label(entry.chats.first.map(title) ?? String(localized: "New Chat"), systemImage: "bubble.left")
                .widgetURL(entry.chats.first.map { ParloLink.chat($0.id).url } ?? ParloLink.newChat.url)
        case .systemSmall:
            SmallChatView(chat: entry.chats.first)
        default:
            // As many rows as the widget has room for, which varies by device.
            ViewThatFits(in: .vertical) {
                ForEach((1...(family == .systemLarge ? 10 : 4)).reversed(), id: \.self) { count in
                    ChatListView(chats: Array(entry.chats.prefix(count)))
                }
            }
        }
    }

    private func title(_ chat: WidgetSnapshot.Chat) -> String {
        "\(chat.emoji) \(chat.title)"
    }
}

/// The newest chat, with a button for a new one.
private struct SmallChatView: View {
    let chat: WidgetSnapshot.Chat?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let chat {
                // The time shares the emoji's row so the title has room for two lines.
                HStack(alignment: .center) {
                    Text(verbatim: chat.emoji)
                        .font(.title2)
                    Spacer(minLength: 4)
                    RelativeTime(date: chat.updatedAt)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(1)
                }
                Text(chat.title)
                    .font(.headline)
                    .lineLimit(2)
            } else {
                Text("No chats yet")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button(intent: NewChatIntent()) {
                Label("New Chat", systemImage: "square.and.pencil")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(chat.map { ParloLink.chat($0.id).url } ?? ParloLink.newChat.url)
    }
}

/// Recent chats as rows that each open their chat.
private struct ChatListView: View {
    let chats: [WidgetSnapshot.Chat]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Parlo")
                    .font(.headline)
                Spacer()
                Link(destination: ParloLink.newChat.url) {
                    Image(systemName: "square.and.pencil")
                        .font(.headline)
                        .accessibilityLabel(Text("New Chat"))
                }
            }
            if chats.isEmpty {
                Spacer()
                Text("No chats yet. Tap ✎ to start one.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ForEach(chats) { chat in
                    Link(destination: ParloLink.chat(chat.id).url) {
                        HStack(spacing: 8) {
                            Text(verbatim: chat.emoji)
                            Text(chat.title)
                                .lineLimit(1)
                                .layoutPriority(1)
                            Spacer(minLength: 4)
                            RelativeTime(date: chat.updatedAt)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                                .lineLimit(1)
                        }
                        .font(.subheadline)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

/// How long ago a chat changed, in its largest unit ("5 min ago"). The
/// system keeps it current without a timeline reload.
private struct RelativeTime: View {
    let date: Date

    var body: some View {
        Text(.currentDate, format: .reference(to: date, allowedFields: [.minute, .hour, .day, .month, .year], maxFieldCount: 1))
    }
}

// MARK: - Control Center

struct NewChatControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "NewChat") {
            ControlWidgetButton(action: NewChatIntent()) {
                Label("New Chat", systemImage: "square.and.pencil")
            }
        }
        .displayName("New Parlo Chat")
        .description("Opens Parlo on a new chat.")
    }
}

#Preview(as: .systemMedium) {
    RecentChatsWidget()
} timeline: {
    RecentChatsEntry(date: .now, chats: RecentChatsEntry.samples)
}
