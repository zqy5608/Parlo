import Foundation

/// Reads and writes the dates models put in tool arguments and results.
public enum ToolDate {
    /// Accepts ISO 8601 with or without a time zone, seconds or time, and
    /// `yyyy-MM-dd HH:mm`. Dates without a zone are read in `timeZone`.
    public static func parse(_ text: String, timeZone: TimeZone = .current) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let iso = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
            iso.formatOptions = options
            if let date = iso.date(from: trimmed) { return date }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) { return date }
        }
        return nil
    }

    /// True for a plain date such as `2026-05-01`, which means the whole day.
    public static func isDateOnly(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count == 10 && parse(trimmed) != nil
    }

    /// ISO 8601 with the zone offset, such as `2026-05-01T09:00:00+08:00`.
    public static func format(_ date: Date, timeZone: TimeZone = .current) -> String {
        let iso = ISO8601DateFormatter()
        iso.timeZone = timeZone
        iso.formatOptions = [.withInternetDateTime]
        return iso.string(from: date)
    }

    /// A line telling the model the current time, for tools that take dates.
    public static func nowDescription(_ date: Date = .now, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = Locale(identifier: "en_US_POSIX")
        let weekday = calendar.weekdaySymbols[calendar.component(.weekday, from: date) - 1]
        return "The current date and time is \(format(date, timeZone: timeZone)) (\(weekday)), time zone \(timeZone.identifier)."
    }
}

/// Builds JSON Schemas for tool parameters.
public enum ToolSchema {
    public static func object(_ properties: [String: JSONValue] = [:], required: [String] = []) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "object", "properties": .object(properties)]
        if !required.isEmpty { schema["required"] = .array(required.map { .string($0) }) }
        return .object(schema)
    }

    public static func string(_ description: String, oneOf values: [String] = []) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "string", "description": .string(description)]
        if !values.isEmpty { schema["enum"] = .array(values.map { .string($0) }) }
        return .object(schema)
    }

    public static func integer(_ description: String) -> JSONValue {
        ["type": "integer", "description": .string(description)]
    }

    public static func number(_ description: String) -> JSONValue {
        ["type": "number", "description": .string(description)]
    }

    public static func boolean(_ description: String) -> JSONValue {
        ["type": "boolean", "description": .string(description)]
    }

    public static func stringArray(_ description: String) -> JSONValue {
        ["type": "array", "items": ["type": "string"], "description": .string(description)]
    }
}

/// Open-Meteo forecasts and place search; free and keyless.
public enum OpenMeteo {
    public static func forecastURL(latitude: Double, longitude: Double, days: Int) -> URL {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(latitude)),
            URLQueryItem(name: "longitude", value: String(longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,relative_humidity_2m,precipitation,weather_code,wind_speed_10m"),
            URLQueryItem(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,sunrise,sunset"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: String(min(max(days, 1), 16))),
        ]
        return components.url!
    }

    public static func geocodingURL(name: String, language: String) -> URL {
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        components.queryItems = [
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "count", value: "1"),
            URLQueryItem(name: "language", value: language),
        ]
        return components.url!
    }

    public struct Place: Sendable, Equatable {
        public let name: String
        public let latitude: Double
        public let longitude: Double
    }

    /// The best match of a place search, named with its region and country.
    public static func place(from data: Data) -> Place? {
        guard let result = (try? JSONDecoder().decode(JSONValue.self, from: data))?["results"]?.arrayValue?.first,
              let latitude = result["latitude"]?.doubleValue,
              let longitude = result["longitude"]?.doubleValue
        else { return nil }
        let parts = [result["name"], result["admin1"], result["country"]].compactMap { $0?.stringValue }
        var unique: [String] = []
        for part in parts where !unique.contains(part) { unique.append(part) }
        return Place(name: unique.joined(separator: ", "), latitude: latitude, longitude: longitude)
    }

    /// A compact forecast for a model to read, with weather codes in words.
    public static func summary(from data: Data, place: String) throws -> JSONValue {
        let root = try JSONDecoder().decode(JSONValue.self, from: data)
        if root["error"]?.boolValue == true {
            throw ProviderError.api(message: root["reason"]?.stringValue ?? "The weather service returned an error.")
        }
        var result: [String: JSONValue] = ["location": .string(place)]
        if let zone = root["timezone"] { result["time_zone"] = zone }

        if let current = root["current"]?.objectValue {
            let units = root["current_units"]?.objectValue ?? [:]
            var now: [String: JSONValue] = [:]
            for (key, value) in current where key != "interval" {
                if key == "weather_code", let code = value.intValue {
                    now["conditions"] = .string(WeatherCode.description(code))
                } else if let unit = units[key]?.stringValue, key != "time", let number = value.doubleValue {
                    now[key] = .string("\(number.formatted(.number.precision(.fractionLength(0...1)))) \(unit)")
                } else {
                    now[key] = value
                }
            }
            result["current"] = .object(now)
        }

        if let daily = root["daily"]?.objectValue, let times = daily["time"]?.arrayValue {
            let units = root["daily_units"]?.objectValue ?? [:]
            let days: [JSONValue] = times.indices.map { index in
                var day: [String: JSONValue] = [:]
                for (key, values) in daily {
                    guard let value = values.arrayValue?[safe: index] else { continue }
                    if key == "weather_code", let code = value.intValue {
                        day["conditions"] = .string(WeatherCode.description(code))
                    } else if key == "time" {
                        day["date"] = value
                    } else if let number = value.doubleValue, let unit = units[key]?.stringValue {
                        day[key] = .string("\(number.formatted(.number.precision(.fractionLength(0...1)))) \(unit)")
                    } else {
                        day[key] = value
                    }
                }
                return .object(day)
            }
            result["daily"] = .array(days)
        }
        return .object(result)
    }
}

/// WMO weather interpretation codes, as Open-Meteo reports them.
public enum WeatherCode {
    public static func description(_ code: Int) -> String {
        switch code {
        case 0: "Clear sky"
        case 1: "Mainly clear"
        case 2: "Partly cloudy"
        case 3: "Overcast"
        case 45, 48: "Fog"
        case 51: "Light drizzle"
        case 53: "Drizzle"
        case 55: "Dense drizzle"
        case 56, 57: "Freezing drizzle"
        case 61: "Light rain"
        case 63: "Rain"
        case 65: "Heavy rain"
        case 66, 67: "Freezing rain"
        case 71: "Light snow"
        case 73: "Snow"
        case 75: "Heavy snow"
        case 77: "Snow grains"
        case 80: "Light rain showers"
        case 81: "Rain showers"
        case 82: "Violent rain showers"
        case 85, 86: "Snow showers"
        case 95: "Thunderstorm"
        case 96, 99: "Thunderstorm with hail"
        default: "Unknown (code \(code))"
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
