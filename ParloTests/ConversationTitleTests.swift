import Testing
@testable import Parlo

struct ConversationTitleTests {
    @Test func usesFirstNonEmptyLine() {
        #expect(Conversation.provisionalTitle(from: "\n  \n  Plan my week  \nmore detail") == "Plan my week")
    }

    @Test func keepsShortTitlesWhole() {
        let text = String(repeating: "a", count: Conversation.titleLimit)
        #expect(Conversation.provisionalTitle(from: text) == text)
    }

    @Test func truncatesLongTitles() {
        let text = String(repeating: "长", count: Conversation.titleLimit + 5)
        let title = Conversation.provisionalTitle(from: text)
        #expect(title == String(repeating: "长", count: Conversation.titleLimit) + "…")
    }

    @Test func emptyInputGivesEmptyTitle() {
        #expect(Conversation.provisionalTitle(from: "  \n ").isEmpty)
    }
}
