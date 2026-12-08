import Foundation
import Testing
@testable import ParloKit

struct MemoryTests {
    let saved = [
        MemoryRecord(id: "m1", content: "Lives in Hangzhou."),
        MemoryRecord(id: "m2", content: "Prefers short answers."),
    ]

    @Test func parsesChangesInsideFencesAndThinking() throws {
        let reply = """
            <think>Let me see.</think>
            ```json
            {"add": ["Has a cat named Mochi."], "update": [{"id": "m1", "content": "Lives in Shanghai."}], "delete": ["m2"]}
            ```
            """
        let changes = try #require(MemoryPrompts.parseChanges(reply))
        #expect(changes.added == ["Has a cat named Mochi."])
        #expect(changes.updated == ["m1": "Lives in Shanghai."])
        #expect(changes.deleted == ["m2"])
    }

    @Test func rejectsRepliesWithoutJSON() {
        #expect(MemoryPrompts.parseChanges("Nothing to remember.") == nil)
    }

    @Test func dropsRepeatsAndUnknownIDs() {
        let changes = MemoryChanges(
            added: ["lives in hangzhou", "Has a cat.", "Has a cat!", "  "],
            updated: ["m2": "Prefers short answers", "m9": "Unknown"],
            deleted: ["m7"]
        ).deduplicated(against: saved)
        #expect(changes.added == ["Has a cat."])
        #expect(changes.updated.isEmpty)
        #expect(changes.deleted.isEmpty)
    }

    @Test func emptyUpdateDeletes() {
        let changes = MemoryChanges(updated: ["m1": " "]).deduplicated(against: saved)
        #expect(changes.deleted == ["m1"])
        #expect(changes.updated.isEmpty)
    }

    @Test func addingWhatAnUpdateSaysIsARepeat() {
        let changes = MemoryChanges(added: ["Lives in Shanghai."], updated: ["m1": "Lives in Shanghai."]).deduplicated(against: saved)
        #expect(changes.added.isEmpty)
        #expect(changes.updated == ["m1": "Lives in Shanghai."])
    }

    @Test func consolidationDropsRepeats() throws {
        let list = try #require(MemoryPrompts.parseConsolidated(#"{"memories": ["Likes tea.", "likes tea", "Works as a nurse."]}"#))
        #expect(list == ["Likes tea.", "Works as a nurse."])
    }

    @Test func systemSectionListsMemoriesWithIDs() {
        let text = MemoryPrompts.systemSection(saved)
        #expect(text.contains("- [m1] Lives in Hangzhou."))
        #expect(MemoryPrompts.systemSection([]).contains("no memories yet"))
    }

    @Test func extractionRequestCarriesTheExchange() {
        let request = MemoryPrompts.extractionRequest(model: "m", memories: saved, exchange: [
            ChatMessage(role: .system, content: "secret system prompt"),
            ChatMessage(role: .user, content: "I moved to Shanghai."),
            ChatMessage(role: .assistant, content: "Noted!"),
        ])
        let prompt = request.messages[0].content
        #expect(prompt.contains("Person: I moved to Shanghai."))
        #expect(prompt.contains("[m1] Lives in Hangzhou."))
        #expect(!prompt.contains("secret system prompt"))
    }
}

struct WorldBookTests {
    @Test func latinKeywordsMatchWholeWords() {
        #expect(LoreMatcher.text("I have a cat.", contains: "cat", caseSensitive: false))
        #expect(LoreMatcher.text("CAT pictures", contains: "cat", caseSensitive: false))
        #expect(!LoreMatcher.text("CAT pictures", contains: "cat", caseSensitive: true))
        #expect(!LoreMatcher.text("a category", contains: "cat", caseSensitive: false))
        #expect(LoreMatcher.text("the old castle, then cat", contains: "cat", caseSensitive: false))
    }

    @Test func otherKeywordsMatchAnywhere() {
        #expect(LoreMatcher.text("我们去西湖边走走", contains: "西湖", caseSensitive: false))
        #expect(LoreMatcher.text("say hi to C++ now", contains: "C++", caseSensitive: false))
    }

    @Test func activeEntriesFollowKeywordsAndSwitches() {
        let entries = [
            LoreEntry(title: "Castle", keywords: ["castle"], content: "Built in 1200."),
            LoreEntry(keywords: ["dragon"], content: "Breathes ice."),
            LoreEntry(title: "World", content: "It is always winter.", isConstant: true),
            LoreEntry(keywords: ["castle"], content: "Off.", isEnabled: false),
            LoreEntry(keywords: ["castle"], content: "  "),
        ]
        let active = LoreMatcher.activeEntries(entries, recentMessages: ["Tell me about the castle."])
        #expect(active.map(\.content) == ["Built in 1200.", "It is always winter."])
        let section = LoreMatcher.systemSection(active)
        #expect(section?.contains("### Castle\nBuilt in 1200.") == true)
        #expect(LoreMatcher.systemSection([]) == nil)
    }

    @Test func keywordListsSplitOnCommas() {
        #expect(LoreEntry.keywords(fromList: "castle, 城堡，龙、 dragon\nice") == ["castle", "城堡", "龙", "dragon", "ice"])
    }

    @Test func entriesRoundTrip() {
        let entries = [LoreEntry(title: "A", keywords: ["x"], content: "y")]
        #expect(LoreEntry.decodeList(LoreEntry.encodeList(entries)) == entries)
        #expect(LoreEntry.encodeList([]) == "")
    }
}

struct SkillDocumentTests {
    @Test func readsFrontMatter() {
        let skill = SkillDocument.parse("""
            ---
            name: pdf-tools
            description: "Fill in PDF forms: fields, checkboxes."
            license: MIT
            ---

            # PDF Tools

            Steps go here.
            """)
        #expect(skill.name == "pdf-tools")
        #expect(skill.description == "Fill in PDF forms: fields, checkboxes.")
        #expect(skill.body == "# PDF Tools\n\nSteps go here.")
    }

    @Test func readsBlockDescriptions() {
        let skill = SkillDocument.parse("---\nname: writer\ndescription: >\n  Writes clear\n  release notes.\n---\nBody")
        #expect(skill.description == "Writes clear release notes.")
    }

    @Test func fallsBackToHeadingAndFirstParagraph() {
        let skill = SkillDocument.parse("# Trip Planner\n\nPlans weekend trips\nwith trains.\n\n## Steps")
        #expect(skill.name == "Trip Planner")
        #expect(skill.description == "Plans weekend trips with trains.")
    }

    @Test func fileTextRoundTrips() {
        let skill = SkillDocument(name: "notes", description: "Use when: taking notes", body: "Do it.")
        #expect(SkillDocument.parse(skill.fileText) == skill)
    }

    @Test func folderNamesAreSlugs() {
        #expect(SkillDocument.folderName(for: "Trip Planner 2") == "trip-planner-2")
        #expect(SkillDocument.folderName(for: "!!!") == "skill")
    }
}

struct LoreImportTests {
    @Test func readsSillyTavernBooks() throws {
        let json = """
            {"name": "Frostlands", "entries": {
              "1": {"key": ["dragon"], "content": "Breathes ice.", "comment": "Dragon", "constant": false, "disable": true},
              "0": {"key": ["castle", "keep"], "content": "Built in 1200.", "comment": "Castle", "constant": true, "disable": false}
            }}
            """
        let book = try #require(LoreImport.entries(fromJSON: json))
        #expect(book.name == "Frostlands")
        #expect(book.entries.map(\.title) == ["Castle", "Dragon"])
        #expect(book.entries[0].keywords == ["castle", "keep"])
        #expect(book.entries[0].isConstant)
        #expect(!book.entries[1].isEnabled)
    }

    @Test func readsPlainLists() throws {
        let book = try #require(LoreImport.entries(fromJSON: #"[{"keywords": ["西湖"], "content": "In Hangzhou."}]"#))
        #expect(book.name == nil)
        #expect(book.entries.first?.keywords == ["西湖"])
        #expect(LoreImport.entries(fromJSON: #"{"entries": {}}"#) == nil)
        #expect(LoreImport.entries(fromJSON: "not json") == nil)
    }
}
