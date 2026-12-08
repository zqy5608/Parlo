import Foundation
import Testing
@testable import ParloKit

struct UsageStatsTests {
    var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    func day(_ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour))!
    }

    @Test func totalsAndModelsInRange() {
        let provider = UUID()
        let records = [
            UsageRecord(date: day(1), providerID: provider, modelID: "a", inputTokens: 100, outputTokens: 10),
            UsageRecord(date: day(2), providerID: provider, modelID: "b", inputTokens: 5, outputTokens: 500, reasoningTokens: 50),
            UsageRecord(date: day(2), providerID: provider, modelID: "a", inputTokens: 20, outputTokens: 2, cachedInputTokens: 8),
            UsageRecord(date: day(9), providerID: provider, modelID: "a", inputTokens: 1000, outputTokens: 1000),
        ]
        let summary = UsageSummary(records: records, from: day(1, hour: 0), to: day(3, hour: 0), calendar: calendar)
        #expect(summary.totals.replies == 3)
        #expect(summary.totals.inputTokens == 125)
        #expect(summary.totals.outputTokens == 512)
        #expect(summary.totals.cachedInputTokens == 8)
        #expect(summary.totals.reasoningTokens == 50)
        #expect(summary.models.map(\.modelID) == ["b", "a"])
        #expect(summary.models.last?.totals.replies == 2)
    }

    @Test func sameModelOnTwoProvidersCountsSeparately() {
        let records = [
            UsageRecord(date: day(1), providerID: UUID(), modelID: "gpt", inputTokens: 1, outputTokens: 1),
            UsageRecord(date: day(1), providerID: UUID(), modelID: "gpt", inputTokens: 1, outputTokens: 1),
        ]
        let summary = UsageSummary(records: records, from: nil, to: day(2), calendar: calendar)
        #expect(summary.models.count == 2)
    }

    @Test func dailyBucketsIncludeEmptyDays() {
        let records = [
            UsageRecord(date: day(1), providerID: nil, modelID: "a", inputTokens: 1, outputTokens: 1),
            UsageRecord(date: day(4, hour: 23), providerID: nil, modelID: "a", inputTokens: 2, outputTokens: 2),
        ]
        let summary = UsageSummary(records: records, from: day(1, hour: 0), to: day(4, hour: 23), calendar: calendar)
        #expect(summary.bucketUnit == .day)
        #expect(summary.buckets.count == 4)
        #expect(summary.buckets.map(\.totals.totalTokens) == [2, 0, 0, 4])
    }

    @Test func longPeriodsGoByMonth() {
        let start = calendar.date(from: DateComponents(year: 2025, month: 1, day: 15))!
        let end = calendar.date(from: DateComponents(year: 2025, month: 6, day: 2))!
        let records = [
            UsageRecord(date: start, providerID: nil, modelID: "a", inputTokens: 3, outputTokens: 0),
            UsageRecord(date: calendar.date(from: DateComponents(year: 2025, month: 3, day: 9))!, providerID: nil, modelID: "a", inputTokens: 4, outputTokens: 0),
        ]
        let summary = UsageSummary(records: records, from: nil, to: end, calendar: calendar)
        #expect(summary.bucketUnit == .month)
        #expect(summary.buckets.count == 6)
        #expect(summary.buckets.map(\.totals.inputTokens) == [3, 0, 4, 0, 0, 0])
    }

    @Test func emptyRecordsGiveOneEmptyBucket() {
        let summary = UsageSummary(records: [], from: nil, to: day(5), calendar: calendar)
        #expect(summary.totals.replies == 0)
        #expect(summary.models.isEmpty)
        #expect(summary.buckets.count == 1)
    }
}
