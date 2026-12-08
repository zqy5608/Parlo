import CoreLocation
import EventKit
import Foundation
import HealthKit
import MapKit
import ParloKit
import UIKit

// MARK: - Calendar and reminders

/// One event store for the app, so permission is asked once.
enum EventStore {
    static let shared = EKEventStore()

    static func requireAccess(to type: EKEntityType) async throws {
        let status = EKEventStore.authorizationStatus(for: type)
        if status == .fullAccess { return }
        let name = type == .event ? "Calendar" : "Reminders"
        guard status == .notDetermined else {
            throw ToolError("\(name) access is off. The person can turn it on in Settings > Apps > Parlo.")
        }
        let granted = type == .event
            ? try await shared.requestFullAccessToEvents()
            : try await shared.requestFullAccessToReminders()
        guard granted else { throw ToolError("The person did not allow \(name) access.") }
    }

    /// The end of a range: a plain date means the end of that day.
    static func rangeEnd(_ text: String) throws -> Date {
        let date = try parseDate(text)
        return ToolDate.isDateOnly(text) ? Calendar.current.date(byAdding: .day, value: 1, to: date) ?? date : date
    }
}

func parseDate(_ text: String) throws -> Date {
    guard let date = ToolDate.parse(text) else {
        throw ToolError("Could not read the date \"\(text)\". Use ISO 8601, such as 2026-05-01T09:00:00.")
    }
    return date
}

struct ListCalendarEventsTool: ChatTool {
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: "list_calendar_events",
            description: "Lists events in the person's calendars that overlap a time range. Dates are ISO 8601; without a time zone they are read in the device's time zone, and a plain date covers the whole day.",
            parameters: ToolSchema.object([
                "start_date": ToolSchema.string("Start of the range, such as 2026-05-01 or 2026-05-01T09:00:00."),
                "end_date": ToolSchema.string("End of the range."),
            ], required: ["start_date", "end_date"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        let start = try parseDate(arguments.string("start_date"))
        let end = try EventStore.rangeEnd(arguments.string("end_date"))
        guard end > start else { throw ToolError("end_date must be after start_date.") }
        try await EventStore.requireAccess(to: .event)
        let store = EventStore.shared
        let events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .sorted { $0.startDate < $1.startDate }
        let items: [JSONValue] = events.prefix(100).map { event in
            var item: [String: JSONValue] = [
                "title": .string(event.title ?? ""),
                "start": .string(ToolDate.format(event.startDate)),
                "end": .string(ToolDate.format(event.endDate)),
                "all_day": .bool(event.isAllDay),
                "calendar": .string(event.calendar?.title ?? ""),
            ]
            if let location = event.location, !location.isEmpty { item["location"] = .string(location) }
            if let notes = event.notes, !notes.isEmpty { item["notes"] = .string(String(notes.prefix(500))) }
            return .object(item)
        }
        return toolJSON(["events": .array(items), "count": .number(Double(events.count))])
    }
}

struct CreateCalendarEventTool: ChatTool {
    let needsApproval = true

    var definition: ToolDefinition {
        ToolDefinition(
            name: "create_calendar_event",
            description: "Adds an event to the person's default calendar.",
            parameters: ToolSchema.object([
                "title": ToolSchema.string("The event title."),
                "start_date": ToolSchema.string("Start, ISO 8601, such as 2026-05-01T09:00:00."),
                "end_date": ToolSchema.string("End, ISO 8601. Defaults to one hour after the start."),
                "all_day": ToolSchema.boolean("Whether it is an all-day event."),
                "location": ToolSchema.string("Where it takes place."),
                "notes": ToolSchema.string("Notes for the event."),
            ], required: ["title", "start_date"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        let start = try parseDate(arguments.string("start_date"))
        let allDay = arguments.bool("all_day") ?? false
        let end = try arguments.optionalString("end_date").map(parseDate) ?? start.addingTimeInterval(allDay ? 86_400 : 3_600)
        guard end >= start else { throw ToolError("end_date must not be before start_date.") }
        try await EventStore.requireAccess(to: .event)
        let store = EventStore.shared
        guard let calendar = store.defaultCalendarForNewEvents else { throw ToolError("There is no calendar to add events to.") }
        let event = EKEvent(eventStore: store)
        event.title = try arguments.string("title")
        event.startDate = start
        event.endDate = end
        event.isAllDay = allDay
        event.location = arguments.optionalString("location")
        event.notes = arguments.optionalString("notes")
        event.calendar = calendar
        try store.save(event, span: .thisEvent)
        return toolJSON([
            "created": true,
            "title": .string(event.title),
            "start": .string(ToolDate.format(start)),
            "end": .string(ToolDate.format(end)),
            "calendar": .string(calendar.title),
        ])
    }
}

/// What a reminder holds, read on EventKit's queue.
private nonisolated struct ReminderInfo: Sendable {
    let title: String
    let due: Date?
    let isCompleted: Bool
    let list: String
    let notes: String?
    let priority: Int
}

private nonisolated func fetchReminders(_ predicate: NSPredicate, in store: EKEventStore) async -> [ReminderInfo] {
    await withCheckedContinuation { continuation in
        store.fetchReminders(matching: predicate) { @Sendable reminders in
            let infos = (reminders ?? []).map { reminder in
                ReminderInfo(
                    title: reminder.title ?? "",
                    due: reminder.dueDateComponents?.date,
                    isCompleted: reminder.isCompleted,
                    list: reminder.calendar?.title ?? "",
                    notes: reminder.notes,
                    priority: reminder.priority
                )
            }
            continuation.resume(returning: infos)
        }
    }
}

struct ListRemindersTool: ChatTool {
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: "list_reminders",
            description: "Lists the person's reminders, open ones first by due date.",
            parameters: ToolSchema.object([
                "include_completed": ToolSchema.boolean("Also list completed reminders. Defaults to false."),
            ])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        try await EventStore.requireAccess(to: .reminder)
        let store = EventStore.shared
        let includeCompleted = arguments.bool("include_completed") ?? false
        let predicate = includeCompleted
            ? store.predicateForReminders(in: nil)
            : store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let reminders = await fetchReminders(predicate, in: store).sorted { lhs, rhs in
            if lhs.isCompleted != rhs.isCompleted { return !lhs.isCompleted }
            return (lhs.due ?? .distantFuture) < (rhs.due ?? .distantFuture)
        }
        let items: [JSONValue] = reminders.prefix(100).map { reminder in
            var item: [String: JSONValue] = ["title": .string(reminder.title), "list": .string(reminder.list)]
            if let due = reminder.due { item["due"] = .string(ToolDate.format(due)) }
            if reminder.isCompleted { item["completed"] = true }
            if let notes = reminder.notes, !notes.isEmpty { item["notes"] = .string(String(notes.prefix(300))) }
            if reminder.priority > 0 { item["priority"] = .number(Double(reminder.priority)) }
            return .object(item)
        }
        return toolJSON(["reminders": .array(items), "count": .number(Double(reminders.count))])
    }
}

struct CreateReminderTool: ChatTool {
    let needsApproval = true

    var definition: ToolDefinition {
        ToolDefinition(
            name: "create_reminder",
            description: "Adds a reminder to the person's default Reminders list.",
            parameters: ToolSchema.object([
                "title": ToolSchema.string("What to be reminded of."),
                "due_date": ToolSchema.string("When it is due, ISO 8601. A plain date has no time."),
                "notes": ToolSchema.string("Notes for the reminder."),
            ], required: ["title"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        try await EventStore.requireAccess(to: .reminder)
        let store = EventStore.shared
        guard let list = store.defaultCalendarForNewReminders() else { throw ToolError("There is no Reminders list to add to.") }
        let reminder = EKReminder(eventStore: store)
        reminder.title = try arguments.string("title")
        reminder.notes = arguments.optionalString("notes")
        reminder.calendar = list
        var result: [String: JSONValue] = ["created": true, "title": .string(reminder.title), "list": .string(list.title)]
        if let dueText = arguments.optionalString("due_date") {
            let due = try parseDate(dueText)
            let units: Set<Calendar.Component> = ToolDate.isDateOnly(dueText)
                ? [.year, .month, .day]
                : [.year, .month, .day, .hour, .minute]
            reminder.dueDateComponents = Calendar.current.dateComponents(units, from: due)
            if !ToolDate.isDateOnly(dueText) { reminder.addAlarm(EKAlarm(absoluteDate: due)) }
            result["due"] = .string(ToolDate.format(due))
        }
        try store.save(reminder, commit: true)
        return toolJSON(.object(result))
    }
}

// MARK: - Location and weather

enum DeviceLocation {
    /// The device's current location, asking for permission the first time.
    static func current() async throws -> CLLocation {
        let session = CLServiceSession(authorization: .whenInUse)
        defer { session.invalidate() }
        return try await withThrowingTaskGroup(of: CLLocation.self) { group in
            group.addTask {
                for try await update in CLLocationUpdate.liveUpdates() {
                    if let location = update.location { return location }
                    if update.authorizationDenied || update.authorizationDeniedGlobally {
                        throw ToolError("Location access is off. The person can turn it on in Settings > Apps > Parlo.")
                    }
                }
                throw ToolError("The location could not be found.")
            }
            group.addTask {
                try await Task.sleep(for: .seconds(20))
                throw ToolError("Finding the location took too long.")
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    /// A readable address for a location, when one is known.
    static func placeName(for location: CLLocation) async -> String? {
        guard let request = MKReverseGeocodingRequest(location: location),
              let item = try? await request.mapItems.first
        else { return nil }
        return item.addressRepresentations?.cityWithContext ?? item.address?.shortAddress ?? item.name
    }
}

struct CurrentLocationTool: ChatTool {
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: "get_current_location",
            description: "Gets the device's current location: coordinates and, when available, the address.",
            parameters: ToolSchema.object()
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        let location = try await DeviceLocation.current()
        var result: [String: JSONValue] = [
            "latitude": .number(location.coordinate.latitude),
            "longitude": .number(location.coordinate.longitude),
            "accuracy_meters": .number(location.horizontalAccuracy.rounded()),
        ]
        if let request = MKReverseGeocodingRequest(location: location),
           let item = try? await request.mapItems.first {
            if let address = item.address?.fullAddress { result["address"] = .string(address) }
            if let city = item.addressRepresentations?.cityWithContext { result["city"] = .string(city) }
        }
        return toolJSON(.object(result))
    }
}

struct WeatherTool: ChatTool {
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: "get_weather",
            description: "Gets current weather and a daily forecast from Open-Meteo. Give a place name, or coordinates, or neither to use the device's location.",
            parameters: ToolSchema.object([
                "location_name": ToolSchema.string("A city or place, such as \"Paris\"."),
                "latitude": ToolSchema.number("Latitude, with longitude."),
                "longitude": ToolSchema.number("Longitude, with latitude."),
                "days": ToolSchema.integer("Days of forecast, 1 to 16. Defaults to 3."),
            ])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        let latitude: Double
        let longitude: Double
        let placeName: String
        if let lat = arguments.double("latitude"), let lon = arguments.double("longitude") {
            (latitude, longitude) = (lat, lon)
            placeName = arguments.optionalString("location_name") ?? "\(lat), \(lon)"
        } else if let name = arguments.optionalString("location_name") {
            let language = Locale.current.language.languageCode?.identifier ?? "en"
            let (data, _) = try await URLSession.shared.data(from: OpenMeteo.geocodingURL(name: name, language: language))
            guard let place = OpenMeteo.place(from: data) else { throw ToolError("No place named \"\(name)\" was found.") }
            (latitude, longitude, placeName) = (place.latitude, place.longitude, place.name)
        } else {
            let location = try await DeviceLocation.current()
            (latitude, longitude) = (location.coordinate.latitude, location.coordinate.longitude)
            placeName = await DeviceLocation.placeName(for: location) ?? "Current location"
        }
        let url = OpenMeteo.forecastURL(latitude: latitude, longitude: longitude, days: arguments.int("days") ?? 3)
        let (data, _) = try await URLSession.shared.data(from: url)
        return toolJSON(try OpenMeteo.summary(from: data, place: placeName))
    }
}

// MARK: - Health

struct HealthSummaryTool: ChatTool {
    let needsApproval = false

    private enum Metric: String, CaseIterable {
        case steps, distance, activeEnergy = "active_energy", flights, exerciseMinutes = "exercise_minutes"
        case heartRate = "heart_rate", restingHeartRate = "resting_heart_rate", sleep, weight

        var quantity: (HKQuantityTypeIdentifier, HKUnit, String)? {
            switch self {
            case .steps: (.stepCount, .count(), "steps")
            case .distance: (.distanceWalkingRunning, .meterUnit(with: .kilo), "km")
            case .activeEnergy: (.activeEnergyBurned, .kilocalorie(), "kcal")
            case .flights: (.flightsClimbed, .count(), "floors")
            case .exerciseMinutes: (.appleExerciseTime, .minute(), "min")
            case .heartRate: (.heartRate, .count().unitDivided(by: .minute()), "bpm")
            case .restingHeartRate: (.restingHeartRate, .count().unitDivided(by: .minute()), "bpm")
            case .weight: (.bodyMass, .gramUnit(with: .kilo), "kg")
            case .sleep: nil
            }
        }

        var isCumulative: Bool { [.steps, .distance, .activeEnergy, .flights, .exerciseMinutes].contains(self) }
    }

    static let store = HKHealthStore()

    var definition: ToolDefinition {
        ToolDefinition(
            name: "health_summary",
            description: "Reads daily values from Apple Health for the last few days: totals for activity, averages for heart rate, hours asleep per night, or recent weight entries.",
            parameters: ToolSchema.object([
                "metric": ToolSchema.string("What to read.", oneOf: Metric.allCases.map(\.rawValue)),
                "days": ToolSchema.integer("How many days back, including today, 1 to 30. Defaults to 7."),
            ], required: ["metric"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        guard HKHealthStore.isHealthDataAvailable() else { throw ToolError("Health data is not available on this device.") }
        guard let metric = Metric(rawValue: try arguments.string("metric")) else {
            throw ToolError("Unknown metric. Use one of: \(Metric.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        let days = min(max(arguments.int("days") ?? 7, 1), 30)
        let calendar = Calendar.current
        let end = Date.now
        let start = calendar.date(byAdding: .day, value: -(days - 1), to: calendar.startOfDay(for: end))!
        let store = Self.store

        let type: HKSampleType = if let (identifier, _, _) = metric.quantity {
            HKQuantityType(identifier)
        } else {
            HKCategoryType(.sleepAnalysis)
        }
        try await store.requestAuthorization(toShare: [], read: [type])

        var result: [String: JSONValue] = ["metric": .string(metric.rawValue)]
        let dayFormatter = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()

        if metric == .sleep {
            let descriptor = HKSampleQueryDescriptor(
                predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: HKQuery.predicateForSamples(withStart: start.addingTimeInterval(-43_200), end: end))],
                sortDescriptors: [SortDescriptor(\.endDate)]
            )
            let asleep = HKCategoryValueSleepAnalysis.allAsleepValues.map(\.rawValue)
            var hoursByNight: [String: Double] = [:]
            for sample in try await descriptor.result(for: store) where asleep.contains(sample.value) {
                hoursByNight[sample.endDate.formatted(dayFormatter), default: 0] += sample.endDate.timeIntervalSince(sample.startDate) / 3_600
            }
            result["unit"] = "hours asleep, by the morning the night ended"
            result["days"] = .array(hoursByNight.keys.sorted().map { night in
                ["date": .string(night), "value": .number((hoursByNight[night]! * 10).rounded() / 10)]
            })
        } else if metric == .weight, let (identifier, unit, label) = metric.quantity {
            let descriptor = HKSampleQueryDescriptor(
                predicates: [.quantitySample(type: HKQuantityType(identifier), predicate: HKQuery.predicateForSamples(withStart: start, end: end))],
                sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)],
                limit: 30
            )
            result["unit"] = .string(label)
            result["entries"] = .array(try await descriptor.result(for: store).map { sample in
                ["date": .string(ToolDate.format(sample.endDate)), "value": .number((sample.quantity.doubleValue(for: unit) * 10).rounded() / 10)]
            })
        } else if let (identifier, unit, label) = metric.quantity {
            let descriptor = HKStatisticsCollectionQueryDescriptor(
                predicate: .quantitySample(type: HKQuantityType(identifier), predicate: HKQuery.predicateForSamples(withStart: start, end: end)),
                options: metric.isCumulative ? .cumulativeSum : [.discreteAverage, .discreteMin, .discreteMax],
                anchorDate: start,
                intervalComponents: DateComponents(day: 1)
            )
            let collection = try await descriptor.result(for: store)
            var items: [JSONValue] = []
            collection.enumerateStatistics(from: start, to: end) { statistics, _ in
                let round = { (value: Double) in (value * 10).rounded() / 10 }
                var item: [String: JSONValue] = ["date": .string(statistics.startDate.formatted(dayFormatter))]
                if metric.isCumulative {
                    guard let sum = statistics.sumQuantity() else { return }
                    item["value"] = .number(round(sum.doubleValue(for: unit)))
                } else {
                    guard let average = statistics.averageQuantity() else { return }
                    item["average"] = .number(round(average.doubleValue(for: unit)))
                    if let min = statistics.minimumQuantity() { item["min"] = .number(round(min.doubleValue(for: unit))) }
                    if let max = statistics.maximumQuantity() { item["max"] = .number(round(max.doubleValue(for: unit))) }
                }
                items.append(.object(item))
            }
            result["unit"] = .string(metric.isCumulative ? "\(label) per day" : label)
            result["days"] = .array(items)
        }

        let isEmpty = (result["days"]?.arrayValue ?? result["entries"]?.arrayValue ?? []).isEmpty
        if isEmpty {
            result["note"] = "No data. There may be none recorded, or Health access for Parlo may be off (Settings > Health > Data Access & Devices)."
        }
        return toolJSON(.object(result))
    }
}

// MARK: - Clipboard

struct ReadClipboardTool: ChatTool {
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(name: "read_clipboard", description: "Reads the text on the clipboard.", parameters: ToolSchema.object())
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        guard let text = UIPasteboard.general.string, !text.isEmpty else { return "The clipboard has no text." }
        return String(text.prefix(20_000))
    }
}

struct WriteClipboardTool: ChatTool {
    let needsApproval = true

    var definition: ToolDefinition {
        ToolDefinition(
            name: "write_clipboard",
            description: "Copies text to the clipboard, replacing what is there.",
            parameters: ToolSchema.object(["text": ToolSchema.string("The text to copy.")], required: ["text"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        UIPasteboard.general.string = try arguments.string("text")
        return "Copied to the clipboard."
    }
}
