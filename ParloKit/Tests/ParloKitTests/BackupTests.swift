import Foundation
import Testing
@testable import ParloKit

struct BackupTests {
    func sampleArchive() -> BackupArchive {
        let date = Date(timeIntervalSince1970: 1_772_357_400.125)
        let providerID = UUID()
        let attachment = BackupArchive.Attachment(
            id: UUID(), filename: "photo.png", mimeType: "image/png", data: Data([0, 1, 2, 255]),
            extractedText: nil, signature: nil, sendsAsText: false, createdAt: date
        )
        let message = BackupArchive.Message(
            id: UUID(), role: "user", content: "Hello", reasoning: "", modelID: nil, providerID: nil, errorMessage: nil,
            inputTokens: 0, outputTokens: 0, cachedInputTokens: 0, reasoningTokens: 0, createdAt: date,
            parentID: nil, toolCallsJSON: "[]", reasoningSignature: nil, translation: "你好", attachments: [attachment]
        )
        return BackupArchive(
            createdAt: date,
            appVersion: "1.0",
            providers: [.init(id: providerID, name: "Local", kind: "openAIChat", baseURL: "http://localhost:8765/v1", modelIDs: ["mock"], headersJSON: "{}", extraBodyJSON: "{}", createdAt: date)],
            conversations: [.init(
                id: UUID(), title: "Greeting", createdAt: date, updatedAt: date, providerID: providerID, modelID: "mock",
                draft: "", reasoningEffort: "auto", isPinned: true, assistantID: nil, currentLeafID: message.id,
                summary: "", summarizedThroughID: nil, toolGroups: nil, instructionIDs: "", messages: [message], draftAttachments: []
            )],
            worldBooks: [.init(id: UUID(), name: "Lore", isEnabled: true, assistantID: nil, scanDepth: 4, entries: [LoreEntry(title: "Castle", keywords: ["castle"], content: "Old.")], sortIndex: 0, createdAt: date)],
            skills: [.init(folder: "haiku", isEnabled: false, files: ["SKILL.md": Data("---\nname: haiku\n---".utf8)])],
            settings: ["speech.rate": .number(0.5), "translation.target": .string("ja")],
            secrets: ["remoteShell.password": "hunter2"]
        )
    }

    @Test func roundTripKeepsEverything() throws {
        let archive = sampleArchive()
        let decoded = try BackupArchive.decode(from: try archive.encoded())
        #expect(decoded.version == BackupArchive.currentVersion)
        #expect(decoded.createdAt == archive.createdAt)
        #expect(decoded.providers == archive.providers)
        #expect(decoded.conversations == archive.conversations)
        #expect(decoded.conversations.first?.messages.first?.attachments.first?.data == Data([0, 1, 2, 255]))
        #expect(decoded.worldBooks == archive.worldBooks)
        #expect(decoded.skills == archive.skills)
        #expect(decoded.settings == archive.settings)
        #expect(decoded.secrets == ["remoteShell.password": "hunter2"])
    }

    @Test func datesKeepMilliseconds() throws {
        let archive = sampleArchive()
        let json = String(decoding: try archive.encoded(), as: UTF8.self)
        #expect(json.contains(".125Z"))
    }

    @Test func secretsCanBeLeftOut() throws {
        var archive = sampleArchive()
        archive.secrets = nil
        let data = try archive.encoded()
        #expect(!String(decoding: data, as: UTF8.self).contains("secrets"))
        #expect(try BackupArchive.decode(from: data).secrets == nil)
    }

    @Test func rejectsNewerVersions() throws {
        var archive = sampleArchive()
        archive.version = BackupArchive.currentVersion + 1
        #expect(throws: BackupError.newerVersion(BackupArchive.currentVersion + 1)) {
            try BackupArchive.decode(from: try archive.encoded())
        }
    }

    @Test func rejectsOtherFiles() {
        #expect(throws: BackupError.notABackup) {
            try BackupArchive.decode(from: Data(#"{"name": "something else"}"#.utf8))
        }
        #expect(throws: BackupError.notABackup) {
            try BackupArchive.decode(from: Data("not json".utf8))
        }
    }

    @Test func filenames() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let date = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 9, minute: 5))!
        let name = BackupArchive.filename(for: date, calendar: calendar)
        #expect(name == "Parlo-Backup-2026-03-01-0905.json")
        #expect(BackupArchive.isBackupFilename(name))
        #expect(!BackupArchive.isBackupFilename("notes.json"))
    }
}

struct BackupSettingsTests {
    @Test func readsPropertyListValues() {
        #expect(JSONValue(propertyList: NSNumber(value: true)) == .bool(true))
        #expect(JSONValue(propertyList: NSNumber(value: 1)) == .number(1))
        #expect(JSONValue(propertyList: 0.75) == .number(0.75))
        #expect(JSONValue(propertyList: "ja") == .string("ja"))
        #expect(JSONValue(propertyList: ["a", "b"]) == .array([.string("a"), .string("b")]))
        #expect(JSONValue(propertyList: Data([1])) == nil)
    }

    @Test func writesPropertyListValues() {
        #expect(JSONValue.number(22).propertyListValue as? Int == 22)
        #expect(JSONValue.number(0.5).propertyListValue as? Double == 0.5)
        #expect(JSONValue.bool(false).propertyListValue as? Bool == false)
        #expect(JSONValue.array([.string("x")]).propertyListValue as? [String] == ["x"])
        #expect(JSONValue.null.propertyListValue == nil)
    }
}
