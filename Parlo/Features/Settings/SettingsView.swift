import SwiftData
import SwiftUI

/// Destinations inside Settings.
enum SettingsRoute: Hashable {
    case addProvider
    case newProvider(ProviderPreset)
    case editProvider(Provider)
    case assistants
    case editAssistant(Assistant)
    /// Quick phrases of one assistant, or the shared ones for nil.
    case quickPhrases(UUID?)
    case webSearch
    case mcpServers
    case editMCPServer(MCPServer)
    case toolPermissions
    case imageGeneration
    case speech
    case transcription
    case translation
    case memory
    case worldBooks
    case editWorldBook(WorldBook)
    case instructions
    case skills
    case workspace
    case usage
    case backup
    case remoteBackup(RemoteBackupKind)
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Provider.createdAt) private var providers: [Provider]
    @State private var path: [SettingsRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section {
                    ForEach(providers) { provider in
                        NavigationLink(value: SettingsRoute.editProvider(provider)) {
                            ProviderRow(provider: provider)
                        }
                    }
                    NavigationLink(value: SettingsRoute.addProvider) {
                        Label("Add Provider", systemImage: "plus")
                    }
                } header: {
                    Text("Providers")
                } footer: {
                    Text("OpenAI, Anthropic, Gemini and any OpenAI-compatible service work, including servers you run yourself.")
                }

                Section {
                    NavigationLink(value: SettingsRoute.assistants) {
                        Label("Assistants", systemImage: "person.2")
                    }
                    NavigationLink(value: SettingsRoute.quickPhrases(nil)) {
                        Label("Quick Phrases", systemImage: "text.bubble")
                    }
                }

                Section("Tools") {
                    NavigationLink(value: SettingsRoute.webSearch) {
                        Label("Web Search", systemImage: "globe")
                    }
                    NavigationLink(value: SettingsRoute.mcpServers) {
                        Label("MCP Servers", systemImage: "server.rack")
                    }
                    NavigationLink(value: SettingsRoute.workspace) {
                        Label("Workspace", systemImage: "folder")
                    }
                    NavigationLink(value: SettingsRoute.toolPermissions) {
                        Label("Always Allowed", systemImage: "hand.raised")
                    }
                }

                Section("Memory & Knowledge") {
                    NavigationLink(value: SettingsRoute.memory) {
                        Label("Memory", systemImage: "brain.head.profile")
                    }
                    NavigationLink(value: SettingsRoute.worldBooks) {
                        Label("World Books", systemImage: "books.vertical")
                    }
                    NavigationLink(value: SettingsRoute.instructions) {
                        Label("Instructions", systemImage: "text.quote")
                    }
                    NavigationLink(value: SettingsRoute.skills) {
                        Label("Skills", systemImage: "wand.and.stars")
                    }
                }

                Section("Data") {
                    NavigationLink(value: SettingsRoute.usage) {
                        Label("Usage", systemImage: "chart.bar")
                    }
                    NavigationLink(value: SettingsRoute.backup) {
                        Label("Backup", systemImage: "externaldrive")
                    }
                }

                Section("Media") {
                    NavigationLink(value: SettingsRoute.imageGeneration) {
                        Label("Image Generation", systemImage: "paintbrush")
                    }
                    NavigationLink(value: SettingsRoute.speech) {
                        Label("Read Aloud", systemImage: "speaker.wave.2")
                    }
                    NavigationLink(value: SettingsRoute.transcription) {
                        Label("Voice Input", systemImage: "mic")
                    }
                    NavigationLink(value: SettingsRoute.translation) {
                        Label("Translation", systemImage: "translate")
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .addProvider:
                    AddProviderView()
                case let .newProvider(preset):
                    ProviderEditView(provider: nil, preset: preset) { path.removeAll() }
                case let .editProvider(provider):
                    ProviderEditView(provider: provider) { path.removeAll() }
                case .assistants:
                    AssistantListView(path: $path)
                case let .editAssistant(assistant):
                    AssistantEditView(assistant: assistant) { path.removeLast() }
                case let .quickPhrases(assistantID):
                    QuickPhraseListView(assistantID: assistantID)
                case .webSearch:
                    WebSearchSettingsView()
                case .mcpServers:
                    MCPServerListView(path: $path)
                case let .editMCPServer(server):
                    MCPServerEditView(server: server) { path.removeLast() }
                case .toolPermissions:
                    ToolPermissionsView()
                case .imageGeneration:
                    ImageGenerationSettingsView()
                case .speech:
                    SpeechSettingsView()
                case .transcription:
                    TranscriptionSettingsView()
                case .translation:
                    TranslationSettingsView()
                case .memory:
                    MemorySettingsView()
                case .worldBooks:
                    WorldBookListView(path: $path)
                case let .editWorldBook(book):
                    WorldBookEditView(book: book)
                case .instructions:
                    InstructionListView()
                case .skills:
                    SkillListView()
                case .workspace:
                    WorkspaceSettingsView()
                case .usage:
                    UsageStatisticsView()
                case .backup:
                    BackupSettingsView()
                case let .remoteBackup(kind):
                    RemoteBackupView(kind: kind)
                }
            }
        }
    }
}

private struct ProviderRow: View {
    let provider: Provider

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.name)
                Text("\(provider.modelIDs.count) models", comment: "Number of models enabled for a provider")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            ProviderAvatar(name: provider.name, kind: provider.kind)
        }
    }
}

#Preview {
    SettingsView()
        .previewEnvironment()
}
