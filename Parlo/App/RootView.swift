import SwiftData
import SwiftUI

/// Sidebar of conversations plus the selected chat. Shows one column when
/// the window is narrow (iPhone, a closed iPhone Duo) and two when it is wide
/// (iPad, an open iPhone Duo), switching live as the window resizes.
struct RootView: View {
    @State private var selection: Conversation?
    @State private var navigation = AppNavigation()

    var body: some View {
        @Bindable var navigation = navigation

        NavigationSplitView {
            ConversationListView(selection: $selection)
        } detail: {
            if let selection {
                ChatView(conversation: selection)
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
    }
}

#Preview {
    RootView()
        .previewEnvironment()
}
