import Foundation

/// The tokens one reply used, as providers report them.
public struct UsageRecord: Sendable, Hashable {
    public var date: Date
    public var providerID: UUID?
    public var modelID: String
    public var inputTokens: Int
    public var outputTokens: Int
    public var cachedInputTokens: Int
    public var reasoningTokens: Int

    public init(date: Date, providerID: UUID?, modelID: String, inputTokens: Int, outputTokens: Int, cachedInputTokens: Int = 0, reasoningTokens: Int = 0) {
        self.date = date
        self.providerID = providerID
        self.modelID = modelID
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedInputTokens = cachedInputTokens
        self.reasoningTokens = reasoningTokens
    }
}

/// Token totals over a set of replies.
public struct UsageTotals: Sendable, Hashable {
    public var replies = 0
    public var inputTokens = 0
    public var outputTokens = 0
    public var cachedInputTokens = 0
    public var reasoningTokens = 0

    public init() {}

    public var totalTokens: Int { inputTokens + outputTokens }

    mutating func add(_ record: UsageRecord) {
        replies += 1
        inputTokens += record.inputTokens
        outputTokens += record.outputTokens
        cachedInputTokens += record.cachedInputTokens
        reasoningTokens += record.reasoningTokens
    }
}

/// Usage over a period: overall, per model and per day or month.
public struct UsageSummary: Sendable {
    public struct ModelUsage: Sendable, Hashable, Identifiable {
        public var providerID: UUID?
        public var modelID: String
        public var totals: UsageTotals
        public var id: String { "\(providerID?.uuidString ?? "-")/\(modelID)" }
    }

    public struct Bucket: Sendable, Hashable, Identifiable {
        /// The start of the day or month.
        public var start: Date
        public var totals: UsageTotals
        public var id: Date { start }
    }

    public var totals: UsageTotals
    /// Models by total tokens, most used first.
    public var models: [ModelUsage]
    /// Every day (or month) of the period in order, including empty ones.
    public var buckets: [Bucket]
    public var bucketUnit: Calendar.Component

    /// Summarizes the records from `start` (nil: the first record) through `end`.
    /// Periods over 90 days are counted by month, shorter ones by day.
    public init(records: [UsageRecord], from start: Date?, to end: Date, calendar: Calendar = .current) {
        let inRange = records.filter { (start == nil || $0.date >= start!) && $0.date <= end }
        var totals = UsageTotals()
        var byModel: [String: ModelUsage] = [:]
        for record in inRange {
            totals.add(record)
            let key = "\(record.providerID?.uuidString ?? "-")/\(record.modelID)"
            byModel[key, default: ModelUsage(providerID: record.providerID, modelID: record.modelID, totals: UsageTotals())].totals.add(record)
        }
        self.totals = totals
        self.models = byModel.values.sorted {
            ($0.totals.totalTokens, $1.modelID) > ($1.totals.totalTokens, $0.modelID)
        }

        let first = start ?? inRange.map(\.date).min() ?? end
        let days = calendar.dateComponents([.day], from: first, to: end).day ?? 0
        let unit: Calendar.Component = days > 90 ? .month : .day
        self.bucketUnit = unit

        var bucketTotals: [Date: UsageTotals] = [:]
        for record in inRange {
            guard let key = calendar.dateInterval(of: unit, for: record.date)?.start else { continue }
            bucketTotals[key, default: UsageTotals()].add(record)
        }
        var buckets: [Bucket] = []
        var cursor = calendar.dateInterval(of: unit, for: first)?.start ?? first
        while cursor <= end, buckets.count < 1000 {
            buckets.append(Bucket(start: cursor, totals: bucketTotals[cursor] ?? UsageTotals()))
            guard let next = calendar.date(byAdding: unit, value: 1, to: cursor) else { break }
            cursor = next
        }
        self.buckets = buckets
    }
}
