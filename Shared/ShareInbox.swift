import Foundation

/// Text and files sent from the share extension, waiting in the shared folder
/// until the app turns each item into a new chat.
nonisolated enum ShareInbox {
    static let folderURL = AppGroup.containerURL.appending(path: "Inbox", directoryHint: .isDirectory)
    private static let textName = "text.txt"
    private static let filesName = "Files"

    struct Item: Sendable {
        var folder: URL
        var text: String
        var files: [URL]
    }

    /// Saves one shared item. It is written under a hidden name and renamed
    /// when complete, so the app never reads half an item.
    static func add(text: String, files: [(name: String, data: Data)], in root: URL = folderURL) throws {
        let manager = FileManager.default
        let id = String(format: "%013.0f", Date.now.timeIntervalSince1970 * 1000) + "-" + UUID().uuidString
        let partial = root.appending(path: ".\(id)", directoryHint: .isDirectory)
        let filesFolder = partial.appending(path: filesName, directoryHint: .isDirectory)
        try manager.createDirectory(at: filesFolder, withIntermediateDirectories: true)
        do {
            try Data(text.utf8).write(to: partial.appending(path: textName))
            var used: Set<String> = []
            for file in files {
                let name = uniqueName(for: file.name, avoiding: used)
                used.insert(name)
                try file.data.write(to: filesFolder.appending(path: name))
            }
            try manager.moveItem(at: partial, to: root.appending(path: id, directoryHint: .isDirectory))
        } catch {
            try? manager.removeItem(at: partial)
            throw error
        }
    }

    /// Complete items, oldest first.
    static func pendingItems(in root: URL = folderURL) -> [Item] {
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return folders
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { folder in
                let text = (try? String(contentsOf: folder.appending(path: textName), encoding: .utf8)) ?? ""
                let files = (try? manager.contentsOfDirectory(
                    at: folder.appending(path: filesName, directoryHint: .isDirectory),
                    includingPropertiesForKeys: nil,
                    options: .skipsHiddenFiles
                )) ?? []
                return Item(folder: folder, text: text, files: files.sorted { $0.lastPathComponent < $1.lastPathComponent })
            }
    }

    static func remove(_ item: Item) {
        try? FileManager.default.removeItem(at: item.folder)
    }

    /// Two shared files can have the same name ("image.jpg"); number the later ones.
    static func uniqueName(for name: String, avoiding used: Set<String>) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        let base = cleaned.isEmpty ? "File" : cleaned
        guard used.contains(base) else { return base }
        let url = URL(filePath: base)
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        for number in 2... {
            let candidate = ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)"
            if !used.contains(candidate) { return candidate }
        }
        return base
    }
}
