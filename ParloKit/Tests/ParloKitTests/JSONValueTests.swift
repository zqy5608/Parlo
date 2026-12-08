import Foundation
import Testing
@testable import ParloKit

struct JSONValueTests {
    @Test func roundTripsAndKeepsIntegersWhole() throws {
        let value = try JSONValue(parsing: #"{"a":1,"b":[true,null,"x",1.5],"c":{"d":-2}}"#)
        #expect(value["a"] == 1)
        #expect(value["b"] == [true, nil, "x", 1.5])
        #expect(value.jsonString == #"{"a":1,"b":[true,null,"x",1.5],"c":{"d":-2}}"#)
    }

    @Test func mergesObjectsRecursivelyAndRemovesNulls() {
        let base: JSONValue = ["model": "m", "options": ["a": 1, "b": 2], "stream_options": ["include_usage": true]]
        let merged = base.merging(["options": ["b": 3, "c": 4], "stream_options": nil, "extra": "x"])
        #expect(merged == ["model": "m", "options": ["a": 1, "b": 3, "c": 4], "extra": "x"])
    }

    @Test func rejectsInvalidText() {
        #expect(throws: (any Error).self) { try JSONValue(parsing: "{not json") }
    }
}
