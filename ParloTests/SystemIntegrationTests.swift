import Foundation
import Testing
@testable import Parlo

struct ParloLinkTests {
    @Test(arguments: [ParloLink.newChat, .inbox, .chat(UUID())])
    func roundTripsThroughItsURL(link: ParloLink) {
        #expect(ParloLink(url: link.url) == link)
    }

    @Test func readsAChatLink() throws {
        let id = UUID()
        let url = try #require(URL(string: "parlo://chat/\(id.uuidString)"))
        #expect(ParloLink(url: url) == .chat(id))
    }

    @Test(arguments: ["https://new", "parlo://settings", "parlo://chat/not-a-uuid", "parlo://chat"])
    func rejectsOtherURLs(string: String) throws {
        let url = try #require(URL(string: string))
        #expect(ParloLink(url: url) == nil)
    }
}

struct ShareInboxTests {
    private func makeFolder() throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "ShareInboxTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func savesTextAndFiles() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        try ShareInbox.add(text: "Look at this", files: [(name: "photo.jpg", data: Data([1, 2, 3]))], in: folder)
        let items = ShareInbox.pendingItems(in: folder)

        #expect(items.count == 1)
        #expect(items.first?.text == "Look at this")
        #expect(items.first?.files.map(\.lastPathComponent) == ["photo.jpg"])
        #expect(try items.first.map { try Data(contentsOf: $0.files[0]) } == Data([1, 2, 3]))
    }

    @Test func numbersFilesWithTheSameName() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        try ShareInbox.add(text: "", files: [(name: "image.png", data: Data([1])), (name: "image.png", data: Data([2]))], in: folder)

        #expect(ShareInbox.pendingItems(in: folder).first?.files.map(\.lastPathComponent) == ["image 2.png", "image.png"])
    }

    @Test func listsItemsOldestFirstAndRemovesThem() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        try ShareInbox.add(text: "first", files: [], in: folder)
        try await Task.sleep(for: .milliseconds(5))
        try ShareInbox.add(text: "second", files: [], in: folder)

        let items = ShareInbox.pendingItems(in: folder)
        #expect(items.map(\.text) == ["first", "second"])

        ShareInbox.remove(items[0])
        #expect(ShareInbox.pendingItems(in: folder).map(\.text) == ["second"])
    }

    @Test func skipsItemsStillBeingWritten() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        try FileManager.default.createDirectory(at: folder.appending(path: ".partial"), withIntermediateDirectories: true)

        #expect(ShareInbox.pendingItems(in: folder).isEmpty)
    }

    @Test func uniqueNames() {
        #expect(ShareInbox.uniqueName(for: "a.txt", avoiding: []) == "a.txt")
        #expect(ShareInbox.uniqueName(for: "a.txt", avoiding: ["a.txt", "a 2.txt"]) == "a 3.txt")
        #expect(ShareInbox.uniqueName(for: "notes", avoiding: ["notes"]) == "notes 2")
        #expect(ShareInbox.uniqueName(for: "  ", avoiding: []) == "File")
        #expect(ShareInbox.uniqueName(for: "a/b.txt", avoiding: []) == "a-b.txt")
    }
}

struct WidgetSnapshotTests {
    @Test func roundTripsExactly() throws {
        let url = URL.temporaryDirectory.appending(path: "widget-snapshot-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        // A date with a fraction of a second: the comparison that decides
        // whether to write again must still see an unchanged list as equal.
        let snapshot = WidgetSnapshot(chats: [
            WidgetSnapshot.Chat(id: UUID(), title: "Weekend in Hangzhou", emoji: "✨", updatedAt: Date(timeIntervalSinceReferenceDate: 812_345_678.123456)),
        ])
        try snapshot.save(to: url)

        #expect(WidgetSnapshot.load(from: url) == snapshot)
    }

    @Test func missingFileGivesAnEmptySnapshot() {
        let url = URL.temporaryDirectory.appending(path: "missing-\(UUID().uuidString).json")
        #expect(WidgetSnapshot.load(from: url).chats.isEmpty)
    }
}
