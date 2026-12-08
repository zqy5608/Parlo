import Charts
import ParloKit
import SwiftData
import SwiftUI

/// Tokens used per day or month and per model, from what providers reported.
struct UsageStatisticsView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Provider.createdAt) private var providers: [Provider]
    @State private var period: Period = .month
    @State private var records: [UsageRecord] = []
    @State private var selectedDate: Date?

    enum Period: String, CaseIterable, Identifiable {
        case week, month, year, all
        var id: Self { self }

        var title: LocalizedStringResource {
            switch self {
            case .week: "7 Days"
            case .month: "30 Days"
            case .year: "12 Months"
            case .all: "All"
            }
        }

        func start(before end: Date, calendar: Calendar) -> Date? {
            let today = calendar.startOfDay(for: end)
            switch self {
            case .week: return calendar.date(byAdding: .day, value: -6, to: today)
            case .month: return calendar.date(byAdding: .day, value: -29, to: today)
            case .year: return calendar.date(byAdding: .month, value: -11, to: calendar.dateInterval(of: .month, for: today)?.start ?? today)
            case .all: return nil
            }
        }
    }

    private var summary: UsageSummary {
        let now = Date.now
        return UsageSummary(records: records, from: period.start(before: now, calendar: .current), to: now)
    }

    var body: some View {
        let summary = summary
        Form {
            Section {
                Picker("Period", selection: $period) {
                    ForEach(Period.allCases) { period in
                        Text(period.title).tag(period)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            Section {
                HStack(alignment: .top) {
                    UsageFigure(title: "Replies", value: summary.totals.replies)
                    UsageFigure(title: "Input Tokens", value: summary.totals.inputTokens)
                    UsageFigure(title: "Output Tokens", value: summary.totals.outputTokens)
                }
                if summary.totals.replies > 0 {
                    UsageChart(summary: summary, selectedDate: $selectedDate)
                        .frame(height: 200)
                        .padding(.vertical, 8)
                }
            } footer: {
                if summary.totals.cachedInputTokens > 0 || summary.totals.reasoningTokens > 0 {
                    Text("Input includes \(summary.totals.cachedInputTokens.formatted()) cached tokens; output includes \(summary.totals.reasoningTokens.formatted()) reasoning tokens.")
                }
            }

            Section {
                if summary.models.isEmpty {
                    Text("No replies in this period.")
                        .foregroundStyle(.secondary)
                }
                ForEach(summary.models) { usage in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(usage.modelID)
                                .lineLimit(1)
                            Spacer()
                            Text(usage.totals.totalTokens.formatted(.number.notation(.compactName)))
                                .monospacedDigit()
                        }
                        HStack {
                            Text(providerName(usage.providerID))
                            Spacer()
                            Text("\(usage.totals.replies) replies · \(usage.totals.inputTokens.formatted(.number.notation(.compactName))) in · \(usage.totals.outputTokens.formatted(.number.notation(.compactName))) out")
                                .monospacedDigit()
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("By Model")
            } footer: {
                Text("Counts come from what each provider reports. Some servers don’t report token usage.")
            }
        }
        .navigationTitle("Usage")
        .task { load() }
    }

    private func providerName(_ id: UUID?) -> String {
        providers.first { $0.id == id }?.name ?? String(localized: "Unknown Provider")
    }

    private func load() {
        var descriptor = FetchDescriptor<Message>(predicate: #Predicate { $0.inputTokens > 0 || $0.outputTokens > 0 })
        descriptor.propertiesToFetch = [\.createdAt, \.providerID, \.modelID, \.inputTokens, \.outputTokens, \.cachedInputTokens, \.reasoningTokens]
        let messages = (try? modelContext.fetch(descriptor)) ?? []
        records = messages.map {
            UsageRecord(
                date: $0.createdAt,
                providerID: $0.providerID,
                modelID: $0.modelID ?? String(localized: "Unknown Model"),
                inputTokens: $0.inputTokens,
                outputTokens: $0.outputTokens,
                cachedInputTokens: $0.cachedInputTokens,
                reasoningTokens: $0.reasoningTokens
            )
        }
    }
}

private struct UsageFigure: View {
    let title: LocalizedStringResource
    let value: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value.formatted(.number.notation(.compactName)))
                .font(.title2.weight(.semibold))
                .monospacedDigit()
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Input and output tokens stacked per day or month. Selecting a bar shows its numbers.
private struct UsageChart: View {
    let summary: UsageSummary
    @Binding var selectedDate: Date?

    private static let inputColor = Color(light: 0x0E93AE, dark: 0x2FB0C6)
    private static let outputColor = Color(light: 0x5856D6, dark: 0x6E6CEB)

    private var selectedBucket: UsageSummary.Bucket? {
        guard let selectedDate else { return nil }
        return summary.buckets.first {
            Calendar.current.isDate($0.start, equalTo: selectedDate, toGranularity: summary.bucketUnit)
        }
    }

    var body: some View {
        let input = String(localized: "Input")
        let output = String(localized: "Output")
        Chart {
            ForEach(summary.buckets) { bucket in
                BarMark(
                    x: .value("Date", bucket.start, unit: summary.bucketUnit),
                    y: .value("Tokens", bucket.totals.inputTokens)
                )
                .foregroundStyle(by: .value("Kind", input))
                BarMark(
                    x: .value("Date", bucket.start, unit: summary.bucketUnit),
                    y: .value("Tokens", bucket.totals.outputTokens)
                )
                .foregroundStyle(by: .value("Kind", output))
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3))
            }
            if let bucket = selectedBucket {
                RuleMark(x: .value("Date", bucket.start, unit: summary.bucketUnit))
                    .foregroundStyle(.secondary.opacity(0.3))
                    .zIndex(-1)
                    .annotation(position: .top, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(bucket.start, format: summary.bucketUnit == .month ? .dateTime.year().month() : .dateTime.month().day())
                                .font(.caption.weight(.semibold))
                            Text("\(bucket.totals.inputTokens.formatted()) in · \(bucket.totals.outputTokens.formatted()) out")
                                .font(.caption2)
                                .monospacedDigit()
                        }
                        .padding(6)
                        .background(.regularMaterial, in: .rect(cornerRadius: 8))
                    }
            }
        }
        .chartForegroundStyleScale([input: Self.inputColor, output: Self.outputColor])
        .chartXSelection(value: $selectedDate)
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine().foregroundStyle(.quaternary)
                AxisValueLabel {
                    if let tokens = value.as(Int.self) {
                        Text(tokens.formatted(.number.notation(.compactName)))
                    }
                }
            }
        }
        .chartLegend(position: .top, alignment: .leading)
    }
}

private extension Color {
    /// A color with separate light and dark appearances, from RGB hex values.
    init(light: UInt32, dark: UInt32) {
        func color(_ hex: UInt32) -> UIColor {
            UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? color(dark) : color(light) })
    }
}
