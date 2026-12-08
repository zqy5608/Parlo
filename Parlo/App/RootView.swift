import SwiftData
import SwiftUI

/// Sidebar of conversations plus the selected chat. Shows one column when
/// the window is narrow (iPhone, a closed iPhone Duo) and two when it is wide
/// (iPad, an open iPhone Duo), switching live as the window resizes.
struct RootView: View {
    @State private var selection: Conversation?
    @State private var navigation = AppNavigation()
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(ChatEngine.self) private var engine

    var body: some View {
        @Bindable var navigation = navigation

        NavigationSplitView {
            ConversationListView(selection: $selection)
        } detail: {
            if let selection {
                ChatView(conversation: selection) { self.selection = $0 }
                    .id(selection.id)
            } else {
                ContentUnavailableView(
                    "No Chat Selected",
                    systemImage: "bubble.left.and.bubble.right",
                    description: Text("Pick a chat from the list or start a new one.")
                )
            }
        }
        .environment(navigation)
        .sheet(isPresented: $navigation.isShowingSettings) {
            SettingsView()
        }
        .modifier(WidgetSnapshotWriter())
        .onReceive(NotificationCenter.default.publisher(for: .parloWillReplaceData)) { _ in
            selection = nil
        }
        .onOpenURL { url in
            if let link = ParloLink(url: url) { open(link) }
        }
        .onChange(of: LinkRouter.shared.pending, initial: true) { _, link in
            guard let link else { return }
            LinkRouter.shared.pending = nil
            open(link)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { open(.inbox) }
        }
        .task {
            _ = Assistant.defaultAssistant(in: modelContext)
            DataMaintenance.linkMessageTrees(in: modelContext)
            DataMaintenance.finishInterruptedToolCalls(in: modelContext)
            engine.resumeInterruptedReplies(in: modelContext)
            OnDeviceProviderSetup.run(in: modelContext)
        }
    }

    /// Opens a link from a widget, a shortcut or the share extension.
    private func open(_ link: ParloLink) {
        switch link {
        case .newChat:
            navigation.isShowingSettings = false
            // An untouched new chat is already what was asked for.
            if let selection, selection.title.isEmpty, selection.messages.isEmpty { return }
            let conversation = Conversation()
            modelContext.insert(conversation)
            selection = conversation
        case let .chat(id):
            guard let conversation = try? modelContext.fetch(FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == id })).first else { return }
            navigation.isShowingSettings = false
            selection = conversation
        case .inbox:
            Task {
                guard let conversation = await ShareInboxImporter.shared.importPending(into: modelContext) else { return }
                navigation.isShowingSettings = false
                selection = conversation
            }
        }
    }
}

#Preview {
    RootView()
        .previewEnvironment()
}
