import Testing
@testable import ParloKit

struct TitleGenerationTests {
    @Test(arguments: [
        ("Weekend Trip Ideas", "Weekend Trip Ideas"),
        ("\"Weekend Trip Ideas.\"", "Weekend Trip Ideas"),
        ("Title: Weekend Trip Ideas", "Weekend Trip Ideas"),
        ("标题：杭州周末游。", "杭州周末游"),
        ("**《杭州周末游》**", "杭州周末游"),
        ("<think>The user asks about trips.</think>\n\nWeekend Trip Ideas", "Weekend Trip Ideas"),
        ("\n\nFirst line\nSecond line", "First line"),
    ])
    func cleansTitle(raw: String, expected: String) {
        #expect(TitleGeneration.cleanTitle(raw) == expected)
    }

    @Test func limitsLength() {
        let title = TitleGeneration.cleanTitle(String(repeating: "x", count: 200))
        #expect(title.count == TitleGeneration.maxLength)
    }

    @Test func includesBothSidesOfTheExchange() {
        let messages = TitleGeneration.messages(userText: "Plan a trip", reply: "Try Hangzhou.")
        #expect(messages.count == 1)
        #expect(messages[0].content.contains("User: Plan a trip"))
        #expect(messages[0].content.contains("Assistant: Try Hangzhou."))
    }
}
