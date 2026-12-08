import ParloKit
import SwiftUI

/// The tool calls of a reply, each as a card that can be expanded.
struct ToolCallList: View {
    let records: [ToolCallRecord]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(records) { record in
                if record.call.name == AskUserTool.name {
                    AskUserCard(record: record)
                } else {
                    ToolCallCard(record: record)
                }
            }
        }
    }
}

private struct ToolCallCard: View {
    let record: ToolCallRecord

    @Environment(ChatEngine.self) private var engine
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.snappy) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    ToolStatusIcon(status: record.status)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(ToolNames.displayName(for: record.call.name))
                            .font(.subheadline.weight(.medium))
                        if let summary = ToolNames.argumentSummary(record.call) {
                            Text(verbatim: summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? Text("Hides the details") : Text("Shows the details"))

            if isExpanded || record.status == .awaitingApproval {
                details
            }

            if record.status == .awaitingApproval, engine.waitingCallIDs.contains(record.id) {
                HStack {
                    Button("Deny", role: .cancel) { engine.resolveApproval(of: record.id, with: .deny) }
                        .buttonStyle(.bordered)
                    Spacer()
                    Button("Always Allow") { engine.resolveApproval(of: record.id, with: .alwaysAllow) }
                        .buttonStyle(.bordered)
                    Button("Allow") { engine.resolveApproval(of: record.id, with: .allow) }
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.small)
            }

            if record.call.name == WebSearchTool.name, record.status == .succeeded {
                SourceList(sources: WebSearchTool.sources(in: record.result))
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            let arguments = ToolNames.prettyArguments(record.call)
            if !arguments.isEmpty {
                DetailBlock(title: "Input", text: arguments)
            }
            if !record.result.isEmpty {
                DetailBlock(title: "Result", text: String(record.result.prefix(4_000)))
            }
        }
    }
}

private struct DetailBlock: View {
    let title: LocalizedStringKey
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(verbatim: text)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ToolStatusIcon: View {
    let status: ToolCallRecord.Status

    var body: some View {
        Group {
            switch status {
            case .running:
                ProgressView().controlSize(.small)
            case .awaitingApproval, .awaitingAnswer:
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
            case .succeeded:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            case .denied:
                Image(systemName: "slash.circle").foregroundStyle(.secondary)
            }
        }
        .frame(width: 20)
        .accessibilityElement()
        .accessibilityLabel(status.label)
    }
}

private extension ToolCallRecord.Status {
    var label: Text {
        switch self {
        case .running: Text("Running")
        case .awaitingApproval: Text("Waiting for approval")
        case .awaitingAnswer: Text("Waiting for your answer")
        case .succeeded: Text("Done")
        case .failed: Text("Failed")
        case .denied: Text("Declined")
        }
    }
}

/// Links to the pages a web search returned.
private struct SourceList: View {
    let sources: [WebSearchResult]

    var body: some View {
        if !sources.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Sources")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(Array(sources.enumerated()), id: \.offset) { index, source in
                    if let url = URL(string: source.url) {
                        Link(destination: url) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(verbatim: "\(index + 1)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(verbatim: source.title)
                                        .font(.caption)
                                        .lineLimit(1)
                                    Text(verbatim: url.host() ?? source.url)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

/// A question the model asked, answered by tapping an option or typing.
private struct AskUserCard: View {
    let record: ToolCallRecord

    @Environment(ChatEngine.self) private var engine
    @State private var answer = ""

    private var arguments: [String: JSONValue] { record.call.argumentsObject }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text(verbatim: arguments.optionalString("question") ?? "")
                    .font(.subheadline.weight(.medium))
            } icon: {
                Image(systemName: "questionmark.bubble.fill").foregroundStyle(.tint)
            }

            if record.status == .awaitingAnswer, engine.waitingCallIDs.contains(record.id) {
                let options = arguments["options"]?.arrayValue?.compactMap(\.stringValue) ?? []
                if !options.isEmpty {
                    FlowLayout(spacing: 8) {
                        ForEach(options, id: \.self) { option in
                            Button(option) { engine.answer(record.id, with: option) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
                HStack {
                    TextField("Your Answer", text: $answer, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...4)
                        .onSubmit(submit)
                    Button("Send", systemImage: "arrow.up.circle.fill", action: submit)
                        .labelStyle(.iconOnly)
                        .font(.title2)
                        .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Button("Skip") { engine.answer(record.id, with: nil) }
                    .font(.caption)
                    .buttonStyle(.borderless)
            } else if record.status == .succeeded {
                Text(verbatim: record.result)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if record.isFinished {
                Text("Not answered")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.tint.opacity(0.08), in: .rect(cornerRadius: 14))
    }

    private func submit() {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        engine.answer(record.id, with: text)
    }
}

/// Lays children out in rows, wrapping when a row is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

/// Readable names and summaries for tool calls.
enum ToolNames {
    static func displayName(for name: String) -> String {
        switch name {
        case WebSearchTool.name: String(localized: "Web Search")
        case "read_url": String(localized: "Read Web Page")
        case "list_calendar_events": String(localized: "Read Calendar")
        case "create_calendar_event": String(localized: "Add Calendar Event")
        case "list_reminders": String(localized: "Read Reminders")
        case "create_reminder": String(localized: "Add Reminder")
        case "get_current_location": String(localized: "Current Location")
        case "get_weather": String(localized: "Weather")
        case "health_summary": String(localized: "Health Data")
        case "read_clipboard": String(localized: "Read Clipboard")
        case "write_clipboard": String(localized: "Copy to Clipboard")
        case "generate_image": String(localized: "Image Generation")
        case "save_memory": String(localized: "Save Memory")
        case "update_memory": String(localized: "Update Memory")
        case "delete_memory": String(localized: "Delete Memory")
        case UseSkillTool.name: String(localized: "Use Skill")
        case "read_skill_file": String(localized: "Read Skill File")
        case "list_files": String(localized: "List Files")
        case "read_file": String(localized: "Read File")
        case "write_file": String(localized: "Write File")
        case "edit_file": String(localized: "Edit File")
        case "find_files": String(localized: "Find Files")
        case "search_files": String(localized: "Search Files")
        case "move_file": String(localized: "Move File")
        case "delete_file": String(localized: "Delete File")
        case RunJavaScriptTool.name: String(localized: "Run JavaScript")
        case RunRemoteCommandTool.name: String(localized: "Run Command")
        default: name
        }
    }

    /// The most telling argument, such as a search query.
    static func argumentSummary(_ call: ToolCall) -> String? {
        let arguments = call.argumentsObject
        for key in ["query", "url", "title", "location_name", "metric", "question", "text", "path", "name", "command", "pattern", "from", "content", "code"] {
            if let value = arguments.optionalString(key) {
                return String(value.replacingOccurrences(of: "\n", with: " ").prefix(80))
            }
        }
        return arguments.values.lazy.compactMap(\.stringValue).first.map { String($0.prefix(80)) }
    }

    static func prettyArguments(_ call: ToolCall) -> String {
        let arguments = call.argumentsObject
        guard !arguments.isEmpty else { return "" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(JSONValue.object(arguments)) else { return call.arguments }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Switches tool groups and instructions on and off for one chat.
struct ToolsMenu: View {
    @Binding var enabled: Set<ToolGroup>
    let servers: [MCPServer]
    /// False for models that take no tools; only instructions are offered.
    var offersTools = true
    var instructions: [PromptInstruction] = []
    @Binding var enabledInstructions: Set<UUID>
    let onManage: () -> Void

    private var activeCount: Int {
        (offersTools ? enabled.count : 0) + instructions.filter { enabledInstructions.contains($0.id) }.count
    }

    var body: some View {
        Menu {
            if offersTools {
                Section {
                    ForEach(ToolCatalog.availableBuiltInGroups, id: \.rawValue) { group in
                        Toggle(isOn: binding(for: group)) {
                            Label { Text(group.title) } icon: { Image(systemName: group.systemImage) }
                        }
                    }
                }
                if !servers.isEmpty {
                    Section("MCP Servers") {
                        ForEach(servers) { server in
                            Toggle(isOn: binding(for: .mcp(server.id))) {
                                Label { Text(verbatim: server.name) } icon: { Image(systemName: "server.rack") }
                            }
                        }
                    }
                }
            }
            if !instructions.isEmpty {
                Section("Instructions") {
                    ForEach(instructions) { instruction in
                        Toggle(isOn: instructionBinding(for: instruction.id)) {
                            Label { Text(verbatim: instruction.title) } icon: { Image(systemName: "text.quote") }
                        }
                    }
                }
            }
            Section {
                Button("Tool Settings", systemImage: "gearshape", action: onManage)
            }
        } label: {
            Label("Tools", systemImage: activeCount == 0 ? "wrench.and.screwdriver" : "wrench.and.screwdriver.fill")
                .labelStyle(.iconOnly)
                .font(.subheadline)
                .padding(8)
        }
        .menuActionDismissBehavior(.disabled)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .tint(activeCount == 0 ? nil : Color.accentColor)
        .accessibilityValue(Text("\(activeCount) on", comment: "Number of tool groups and instructions switched on"))
    }

    private func instructionBinding(for id: UUID) -> Binding<Bool> {
        Binding(
            get: { enabledInstructions.contains(id) },
            set: { isOn in
                if isOn { enabledInstructions.insert(id) } else { enabledInstructions.remove(id) }
            }
        )
    }

    private func binding(for group: ToolGroup) -> Binding<Bool> {
        Binding(
            get: { enabled.contains(group) },
            set: { isOn in
                if isOn { enabled.insert(group) } else { enabled.remove(group) }
            }
        )
    }
}
