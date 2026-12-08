import Foundation

/// The folder the app shares with its widgets and share extension.
nonisolated enum AppGroup {
    static let identifier = "group.com.bo0lean.parlo"

    /// The shared folder, or a private one in tests and previews where the
    /// group isn't available, so callers never have to handle its absence.
    static var containerURL: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
            ?? URL.temporaryDirectory.appending(path: identifier, directoryHint: .isDirectory)
    }
}

/// The places in the app a link can open: a new chat, one chat, or the items
/// waiting from the share extension.
nonisolated enum ParloLink: Hashable, Sendable {
    case newChat
    case chat(UUID)
    case inbox

    static let scheme = "parlo"

    init?(url: URL) {
        guard url.scheme == Self.scheme else { return nil }
        switch url.host() {
        case "new": self = .newChat
        case "inbox": self = .inbox
        case "chat":
            guard let id = UUID(uuidString: url.lastPathComponent) else { return nil }
            self = .chat(id)
        default: return nil
        }
    }

    var url: URL {
        switch self {
        case .newChat: URL(string: "parlo://new")!
        case .inbox: URL(string: "parlo://inbox")!
        case let .chat(id): URL(string: "parlo://chat/\(id.uuidString)")!
        }
    }
}
