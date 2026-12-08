import Foundation
@testable import ParloKit
import Testing

struct ToolSupportTests {
    let zone = TimeZone(identifier: "Asia/Shanghai")!

    @Test func parsesDatesWithAndWithoutZones() throws {
        let withZone = try #require(ToolDate.parse("2026-05-01T09:00:00Z"))
        #expect(ToolDate.format(withZone, timeZone: zone) == "2026-05-01T17:00:00+08:00")

        let local = try #require(ToolDate.parse("2026-05-01T09:30", timeZone: zone))
        #expect(ToolDate.format(local, timeZone: zone) == "2026-05-01T09:30:00+08:00")

        let spaced = try #require(ToolDate.parse("2026-05-01 18:05", timeZone: zone))
        #expect(ToolDate.format(spaced, timeZone: zone) == "2026-05-01T18:05:00+08:00")

        #expect(ToolDate.isDateOnly("2026-05-01"))
        #expect(!ToolDate.isDateOnly("2026-05-01T10:00"))
        #expect(ToolDate.parse("next tuesday") == nil)
    }

    @Test func describesNow() {
        let date = ToolDate.parse("2026-05-01T09:46:40+08:00")! // a Friday
        #expect(ToolDate.nowDescription(date, timeZone: zone) == "The current date and time is 2026-05-01T09:46:40+08:00 (Friday), time zone Asia/Shanghai.")
    }

    @Test func buildsSchemas() {
        let schema = ToolSchema.object(["city": ToolSchema.string("A city", oneOf: ["a", "b"])], required: ["city"])
        #expect(schema["type"] == "object")
        #expect(schema["required"] == ["city"])
        #expect(schema["properties"]?["city"]?["enum"] == ["a", "b"])
    }

    @Test func readsPlaceSearch() throws {
        let data = Data(#"{"results":[{"name":"Paris","latitude":48.85,"longitude":2.35,"admin1":"Île-de-France","country":"France"}]}"#.utf8)
        let place = try #require(OpenMeteo.place(from: data))
        #expect(place == OpenMeteo.Place(name: "Paris, Île-de-France, France", latitude: 48.85, longitude: 2.35))
        #expect(OpenMeteo.place(from: Data(#"{"generationtime_ms":0.1}"#.utf8)) == nil)
    }

    @Test func summarizesForecast() throws {
        let data = Data("""
        {"timezone":"Europe/Paris",
         "current_units":{"time":"iso8601","interval":"seconds","temperature_2m":"°C","weather_code":"wmo code"},
         "current":{"time":"2026-05-01T10:00","interval":900,"temperature_2m":14.26,"weather_code":61},
         "daily_units":{"time":"iso8601","temperature_2m_max":"°C","weather_code":"wmo code"},
         "daily":{"time":["2026-05-01","2026-05-02"],"temperature_2m_max":[18.0,20.5],"weather_code":[3,0]}}
        """.utf8)
        let summary = try OpenMeteo.summary(from: data, place: "Paris")
        #expect(summary["location"] == "Paris")
        #expect(summary["current"]?["conditions"] == "Light rain")
        #expect(summary["current"]?["temperature_2m"] == "14.3 °C")
        #expect(summary["current"]?["interval"] == nil)
        let days = try #require(summary["daily"]?.arrayValue)
        #expect(days.count == 2)
        #expect(days[1]["date"] == "2026-05-02")
        #expect(days[1]["conditions"] == "Clear sky")
        #expect(days[1]["temperature_2m_max"] == "20.5 °C")
    }

    @Test func reportsForecastErrors() {
        let data = Data(#"{"error":true,"reason":"Latitude must be in range of -90 to 90°."}"#.utf8)
        #expect(throws: ProviderError.self) { try OpenMeteo.summary(from: data, place: "Nowhere") }
    }
}
