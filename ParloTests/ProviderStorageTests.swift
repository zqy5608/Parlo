import Foundation
import Testing
@testable import Parlo

struct ProviderStorageTests {
    @Test func readsLegacySingleKeyAndJSONLists() {
        #expect(APIKeyList.decode(nil) == [])
        #expect(APIKeyList.decode("") == [])
        #expect(APIKeyList.decode("sk-old") == ["sk-old"])
        #expect(APIKeyList.decode(#"["a","b"]"#) == ["a", "b"])
    }

    @Test func encodesTrimmedNonEmptyKeys() {
        #expect(APIKeyList.encode([" a ", "", "b\n"]) == #"["a","b"]"#)
        #expect(APIKeyList.encode(["", "  "]) == "")
        #expect(APIKeyList.decode(APIKeyList.encode(["x", "y"])) == ["x", "y"])
    }

    @Test func roundTripsHeaders() {
        let headers = [HeaderField(name: "X-Title", value: "Parlo"), HeaderField(name: "X-Env", value: "dev")]
        #expect(HeaderField.decodeList(HeaderField.encodeList(headers)) == headers)
        #expect(HeaderField.encodeList([]) == "")
        #expect(HeaderField.decodeList("not json") == [])
    }
}

struct PromptVariablesTests {
    private let date = Date(timeIntervalSince1970: 1_765_000_000) // 2025-12-06
    private let locale = Locale(identifier: "en_US")

    @Test func fillsKnownPlaceholders() {
        let text = PromptVariables.fill("Model {{model}} on {{weekday}}, {{date}}.", modelID: "gpt-x", now: date, locale: locale)
        #expect(text.hasPrefix("Model gpt-x on "))
        #expect(text.contains("2025"))
        #expect(!text.contains("{{"))
    }

    @Test func leavesOtherTextAlone() {
        #expect(PromptVariables.fill("No placeholders {here}", modelID: "m", now: date, locale: locale) == "No placeholders {here}")
        #expect(PromptVariables.fill("{{unknown}}", modelID: "m", now: date, locale: locale) == "{{unknown}}")
    }
}

struct ConversationSearchTests {
    @Test func snippetCentresOnTheMatch() {
        let content = String(repeating: "a", count: 100) + " needle " + String(repeating: "b", count: 100)
        let snippet = ConversationListView.snippet(of: content, around: "NEEDLE")
        #expect(snippet.hasPrefix("…"))
        #expect(snippet.hasSuffix("…"))
        #expect(snippet.contains("needle"))
        #expect(ConversationListView.snippet(of: "short\ntext", around: "text") == "short text")
    }
}
