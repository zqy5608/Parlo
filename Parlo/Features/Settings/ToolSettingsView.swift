import ParloKit
import SwiftData
import SwiftUI

/// Picks the web search service and stores its key.
struct WebSearchSettingsView: View {
    @AppStorage(WebSearchSettings.serviceKey) private var serviceRaw = WebSearchService.tavily.rawValue
    @AppStorage(WebSearchSettings.searxngURLKey) private var searxngURL = ""
    @State private var apiKey = ""
    @State private var testResult: String?
    @State private var isTesting = false

    private var service: WebSearchService {
        WebSearchService(rawValue: serviceRaw) ?? .tavily
    }

    var body: some View {
        Form {
            Section {
                Picker("Service", selection: $serviceRaw) {
                    ForEach(WebSearchService.allCases, id: \.rawValue) { service in
                        Text(verbatim: service.displayName).tag(service.rawValue)
                    }
                }
            } footer: {
                Text("Chats with Web Search switched on in the tools menu use this service.")
            }

            if service.needsAPIKey {
                Section {
                    SecureField("API Key", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(saveKey)
                    if let page = service.keyPage {
                        Link("Get an API Key", destination: page)
                    }
                } header: {
                    Text("API Key")
                } footer: {
                    Text("Stored in the Keychain on this device.")
                }
            }

            if service.needsBaseURL {
                Section {
                    TextField("Instance URL", text: $searxngURL, prompt: Text(verbatim: "https://searx.example.org"))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("SearXNG Instance")
                } footer: {
                    Text("The instance must allow JSON results (format: json in its settings).")
                }
            }

            Section {
                Button {
                    test()
                } label: {
                    HStack {
                        Text("Test Search")
                        Spacer()
                        if isTesting { ProgressView() }
                    }
                }
                .disabled(isTesting)
                if let testResult {
                    Text(verbatim: testResult)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Web Search")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { apiKey = WebSearchSettings.apiKey(for: service) }
        .onChange(of: serviceRaw) { apiKey = WebSearchSettings.apiKey(for: service); testResult = nil }
        .onChange(of: apiKey) { saveKey() }
    }

    private func saveKey() {
        try? WebSearchSettings.setAPIKey(apiKey, for: service)
    }

    private func test() {
        saveKey()
        isTesting = true
        testResult = nil
        Task {
            do {
                let results = try await WebSearchSettings.client().search("Swift programming language", count: 3)
                testResult = String(localized: "Found \(results.count) results.") + "\n" + results.map(\.title).joined(separator: "\n")
            } catch {
                testResult = error.localizedDescription
            }
            isTesting = false
        }
    }
}

extension WebSearchService {
    var displayName: String {
        switch self {
        case .tavily: "Tavily"
        case .brave: "Brave Search"
        case .exa: "Exa"
        case .searxng: "SearXNG"
        }
    }

    var keyPage: URL? {
        switch self {
        case .tavily: URL(string: "https://app.tavily.com")
        case .brave: URL(string: "https://api-dashboard.search.brave.com")
        case .exa: URL(string: "https://dashboard.exa.ai")
        case .searxng: nil
        }
    }
}

/// The MCP servers chats can use.
struct MCPServerListView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \MCPServer.createdAt) private var servers: [MCPServer]
    @Binding var path: [SettingsRoute]

    var body: some View {
        List {
            ForEach(servers) { server in
                NavigationLink(value: SettingsRoute.editMCPServer(server)) {
                    MCPServerRow(server: server)
                }
            }
            .onDelete { offsets in
                for index in offsets { delete(servers[index]) }
            }
        }
        .overlay {
            if servers.isEmpty {
                ContentUnavailableView(
                    "No MCP Servers",
                    systemImage: "server.rack",
                    description: Text("Add a server that speaks the Model Context Protocol over HTTP to give chats its tools.")
                )
            }
        }
        .navigationTitle("MCP Servers")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add Server", systemImage: "plus") {
                    let server = MCPServer(name: String(localized: "New Server"), urlString: "")
                    modelContext.insert(server)
                    path.append(.editMCPServer(server))
                }
            }
        }
    }

    private func delete(_ server: MCPServer) {
        MCPConnections.shared.disconnect(server.id)
        server.removeSecrets()
        modelContext.delete(server)
    }
}

private struct MCPServerRow: View {
    let server: MCPServer

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(verbatim: server.name)
                if !server.isEnabled {
                    Text("Off")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text(verbatim: server.urlString)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

struct MCPServerEditView: View {
    @Bindable var server: MCPServer
    let onDeleted: () -> Void

    @Environment(\.modelContext) private var modelContext
    @State private var headers: [HeaderField] = []
    @State private var isConfirmingDelete = false
    @State private var isRefreshing = false

    private var connections: MCPConnections { .shared }

    var body: some View {
        Form {
            Section {
                LabeledContent("Name") {
                    TextField("Name", text: $server.name)
                        .multilineTextAlignment(.trailing)
                }
                TextField("URL", text: $server.urlString, prompt: Text(verbatim: "https://example.com/mcp"))
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Picker("Transport", selection: $server.transport) {
                    Text("Streamable HTTP").tag(MCPTransport.streamableHTTP)
                    Text("SSE (Legacy)").tag(MCPTransport.sse)
                }
                Toggle("Enabled", isOn: $server.isEnabled)
                Toggle("Ask Before Running Tools", isOn: $server.asksBeforeRunning)
            } footer: {
                Text("Parlo connects to remote servers over HTTP. Servers that run as local commands are not supported on iPhone and iPad.")
            }

            Section {
                ForEach($headers) { $field in
                    HStack {
                        TextField("Name", text: $field.name)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Value", text: $field.value)
                    }
                }
                .onDelete { headers.remove(atOffsets: $0) }
                Button("Add Header", systemImage: "plus") {
                    headers.append(HeaderField(name: "", value: ""))
                }
            } header: {
                Text("Headers")
            } footer: {
                Text("Sent with every request, for example Authorization. Stored in the Keychain.")
            }

            Section {
                Button {
                    refresh()
                } label: {
                    HStack {
                        Text("Connect and List Tools")
                        Spacer()
                        if isRefreshing { ProgressView() }
                    }
                }
                .disabled(isRefreshing || server.config == nil)

                switch connections.status[server.id] {
                case let .failed(message):
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                default:
                    EmptyView()
                }

                ForEach(server.tools, id: \.name) { tool in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: tool.name)
                            .font(.subheadline.monospaced())
                        if !tool.description.isEmpty {
                            Text(verbatim: tool.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                    }
                }
            } header: {
                Text("Tools")
            }

            Section {
                Button("Delete Server", role: .destructive) {
                    isConfirmingDelete = true
                }
            }
        }
        .navigationTitle(server.name.isEmpty ? String(localized: "MCP Server") : server.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { headers = server.headers() }
        .onChange(of: headers) {
            try? server.setHeaders(headers)
        }
        .onChange(of: server.urlString) { connections.disconnect(server.id) }
        .onChange(of: server.transportRaw) { connections.disconnect(server.id) }
        .confirmationDialog("Delete this server?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
            Button("Delete Server", role: .destructive) {
                connections.disconnect(server.id)
                server.removeSecrets()
                modelContext.delete(server)
                onDeleted()
            }
        }
    }

    private func refresh() {
        try? server.setHeaders(headers)
        connections.disconnect(server.id)
        isRefreshing = true
        Task {
            _ = try? await connections.refreshTools(of: server)
            isRefreshing = false
        }
    }
}

/// Tools that run without asking, with a way to take that back.
struct ToolPermissionsView: View {
    @State private var allowed: [String] = []

    var body: some View {
        Form {
            Section {
                ForEach(allowed, id: \.self) { name in
                    Text(verbatim: ToolNames.displayName(for: name))
                }
                .onDelete { offsets in
                    allowed.remove(atOffsets: offsets)
                    UserDefaults.standard.set(allowed, forKey: ToolPermissions.key)
                }
            } footer: {
                Text("Tools that change your data or reach other services ask before they run, unless you chose Always Allow. Swipe to ask again.")
            }
            if !allowed.isEmpty {
                Section {
                    Button("Ask Again for All Tools", role: .destructive) {
                        ToolPermissions.reset()
                        allowed = []
                    }
                }
            }
        }
        .overlay {
            if allowed.isEmpty {
                ContentUnavailableView("No Always-Allowed Tools", systemImage: "hand.raised")
            }
        }
        .navigationTitle("Always Allowed")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { allowed = ToolPermissions.alwaysAllowed.sorted() }
    }
}

/// Toggles for the tool groups an assistant's new chats start with.
struct AssistantToolsSection: View {
    @Bindable var assistant: Assistant
    @Query(sort: \MCPServer.createdAt) private var servers: [MCPServer]

    var body: some View {
        Section {
            ForEach(ToolCatalog.availableBuiltInGroups, id: \.rawValue) { group in
                Toggle(isOn: binding(for: group)) {
                    Label { Text(group.title) } icon: { Image(systemName: group.systemImage) }
                }
            }
            ForEach(servers) { server in
                Toggle(isOn: binding(for: .mcp(server.id))) {
                    Label { Text(verbatim: server.name) } icon: { Image(systemName: "server.rack") }
                }
            }
        } header: {
            Text("Tools")
        } footer: {
            Text("New chats with this assistant start with these tools. You can change them per chat from the input bar. The model must support tool calling.")
        }
    }

    private func binding(for group: ToolGroup) -> Binding<Bool> {
        Binding(
            get: { ToolGroup.decodeSet(assistant.toolGroupsRaw).contains(group) },
            set: { isOn in
                var groups = ToolGroup.decodeSet(assistant.toolGroupsRaw)
                if isOn { groups.insert(group) } else { groups.remove(group) }
                assistant.toolGroupsRaw = ToolGroup.encodeSet(groups)
            }
        )
    }
}
