import Foundation
import ParloKit

/// A skill on this device: a folder holding `SKILL.md` and any files it refers to.
struct InstalledSkill: Identifiable, Hashable {
    let folder: URL
    var document: SkillDocument

    var id: String { folder.lastPathComponent }
    var name: String { document.name.isEmpty ? id : document.name }
    var isEnabled: Bool { !SkillStore.disabledIDs.contains(id) }

    /// Files besides `SKILL.md`, as paths inside the skill folder.
    var files: [String] {
        WorkspaceFileSystem(root: folder).allFiles().filter { $0 != SkillStore.fileName }.sorted()
    }
}

/// Keeps skills as folders in Application Support, the layout skills are
/// shared in, so a folder copied from a computer works as it is.
enum SkillStore {
    static let fileName = "SKILL.md"
    static let disabledKey = "disabledSkills"

    static var directory: URL {
        let url = URL.applicationSupportDirectory.appendingPathComponent("Skills", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static var disabledIDs: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: disabledKey) ?? [])
    }

    static func setEnabled(_ isEnabled: Bool, for skill: InstalledSkill) {
        var disabled = disabledIDs
        if isEnabled { disabled.remove(skill.id) } else { disabled.insert(skill.id) }
        UserDefaults.standard.set(disabled.sorted(), forKey: disabledKey)
    }

    static func all() -> [InstalledSkill] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return folders.compactMap { folder in
            guard let text = try? String(contentsOf: folder.appendingPathComponent(fileName), encoding: .utf8) else { return nil }
            return InstalledSkill(folder: folder, document: SkillDocument.parse(text))
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func enabled() -> [InstalledSkill] {
        all().filter(\.isEnabled)
    }

    /// The skill a model asked for, by name or folder name.
    static func skill(named name: String) -> InstalledSkill? {
        let skills = enabled()
        return skills.first { $0.name == name || $0.id == name }
            ?? skills.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    /// Copies in a skill folder, or a single Markdown file as a new skill.
    /// Replaces an installed skill with the same folder name.
    @discardableResult
    static func install(from url: URL) throws -> InstalledSkill {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        if isDirectory.boolValue {
            let skillFile = url.appendingPathComponent(fileName)
            guard let text = try? String(contentsOf: skillFile, encoding: .utf8) else {
                throw SkillStoreError.noSkillFile(url.lastPathComponent)
            }
            let document = SkillDocument.parse(text)
            let destination = directory.appendingPathComponent(SkillDocument.folderName(for: url.lastPathComponent))
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.copyItem(at: url, to: destination)
            return InstalledSkill(folder: destination, document: document)
        } else {
            let text = try String(contentsOf: url, encoding: .utf8)
            var document = SkillDocument.parse(text)
            if document.name.isEmpty { document.name = url.deletingPathExtension().lastPathComponent }
            return try save(document, replacing: nil)
        }
    }

    /// Writes a skill's `SKILL.md`, in a new folder or the skill's own.
    @discardableResult
    static func save(_ document: SkillDocument, replacing skill: InstalledSkill?) throws -> InstalledSkill {
        let folder = skill?.folder ?? uniqueFolder(for: document.name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(document.fileText.utf8).write(to: folder.appendingPathComponent(fileName), options: .atomic)
        return InstalledSkill(folder: folder, document: document)
    }

    static func delete(_ skill: InstalledSkill) {
        try? FileManager.default.removeItem(at: skill.folder)
        setEnabled(true, for: skill)
    }

    private static func uniqueFolder(for name: String) -> URL {
        let base = SkillDocument.folderName(for: name)
        var candidate = directory.appendingPathComponent(base)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base)-\(number)")
            number += 1
        }
        return candidate
    }
}

enum SkillStoreError: LocalizedError {
    case noSkillFile(String)

    var errorDescription: String? {
        switch self {
        case let .noSkillFile(folder):
            String(localized: "“\(folder)” has no SKILL.md file.", comment: "Error when importing a skill folder; the argument is the folder name")
        }
    }
}

/// The folder whose files models work on, shown in the Files app under Parlo.
enum Workspace {
    static var directory: URL {
        let url = URL.documentsDirectory.appendingPathComponent("Workspace", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static var fileSystem: WorkspaceFileSystem { WorkspaceFileSystem(root: directory) }
}
