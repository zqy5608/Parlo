import Testing
@testable import ParloKit

struct ServerSentEventTests {
    @Test func blankLineSeparatesEvents() {
        let events = ServerSentEventParser.events(in: "data: one\n\ndata: two\n\n")
        #expect(events == [ServerSentEvent(data: "one"), ServerSentEvent(data: "two")])
    }

    @Test func acceptsCRLFAndCR() {
        let events = ServerSentEventParser.events(in: "data: a\r\n\r\ndata: b\r\rdata: c\n\n")
        #expect(events.map(\.data) == ["a", "b", "c"])
    }

    @Test func joinsMultipleDataLines() {
        let events = ServerSentEventParser.events(in: "data: first\ndata: second\n\n")
        #expect(events == [ServerSentEvent(data: "first\nsecond")])
    }

    @Test func readsEventTypeAndIgnoresComments() {
        let events = ServerSentEventParser.events(in: ": keep-alive\nevent: delta\ndata: x\nid: 7\n\n")
        #expect(events == [ServerSentEvent(event: "delta", data: "x")])
    }

    @Test func keepsValueWithoutLeadingSpace() {
        let events = ServerSentEventParser.events(in: "data:{\"a\":1}\n\n")
        #expect(events.first?.data == "{\"a\":1}")
    }

    @Test func dispatchesFinalEventWithoutTrailingBlankLine() {
        let events = ServerSentEventParser.events(in: "data: one\n\ndata: [DONE]")
        #expect(events.map(\.data) == ["one", "[DONE]"])
    }

    @Test func keepsMultibyteCharactersIntact() {
        let events = ServerSentEventParser.events(in: "data: 你好，世界 👋\n\n")
        #expect(events.first?.data == "你好，世界 👋")
    }
}
