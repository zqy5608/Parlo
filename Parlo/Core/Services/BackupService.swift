import Foundation
import ParloKit
import SwiftData

/// How a backup comes back.
enum RestoreMode {
    /// Adds what this device doesn't have yet and leaves everything else alone.
    case merge
    /// Deletes everything first, so the device matches the backup.
    case replace
}

extension Notification.Name {
    /// Posted just before a restore deletes all data, so every window lets go
    /// of the chat it shows.
    static let parloWillReplaceData = Notification.Name("ParloWillReplaceData")
}

/// Turns everything the app stores into a `BackupArchive` and back.
enum BackupService {
    static let includeSecretsKey = "backup.includeSecrets"

    /// Preferences that travel with a backup. The backup servers' own
    /// settings stay on the device: they are needed to fetch a backup.
    static var settingsKeys: [String] {
        [
            DefaultModel.providerIDKey, DefaultModel.modelIDKey,
            MemorySettings.autoExtractKey,
            MediaSettings.cloudVoiceKey, MediaSettings.imageSizeKey, MediaSettings.speechEngineKey, MediaSettings.speechRateKey,
            MediaSettings.systemVoiceKey, MediaSettings.transcriptionEngineKey, MediaSettings.translationEngineKey,
            MediaSettings.translationTargetKey,
            RemoteShell.enabledKey, RemoteShell.hostKey, RemoteShell.portKey, RemoteShell.usernameKey, RemoteShell.knownHostKeyKey,
            WebSearchSettings.serviceKey, WebSearchSettings.searxngURLKey,
            ToolPermissions.key, OnDeviceProviderSetup.didRunKey, "assistantFilter",
        ] + MediaService.allCases.flatMap { [$0.providerKey, $0.modelKey] }
    }

    /// Keychain items that belong to these providers and servers, plus the
    /// app-wide ones.
    static func secretAccounts(providerIDs: [UUID], mcpServerIDs: [UUID]) -> [String] {
        providerIDs.map(\.uuidString)
            + mcpServerIDs.map { "mcp.\($0.uuidString).headers" }
            + WebSearchService.allCases.map(WebSearchSettings.keychainAccount(for:))
            + [RemoteShell.passwordAccount, RemoteShell.privateKeyAccount]
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    // MARK: - Backing up

    static func makeArchive(in context: ModelContext, includeSecrets: Bool) throws -> BackupArchive {
        let providers = try context.fetch(FetchDescriptor<Provider>(sortBy: [SortDescriptor(\.createdAt)]))
        let mcpServers = try context.fetch(FetchDescriptor<MCPServer>(sortBy: [SortDescriptor(\.createdAt)]))

        let defaults = UserDefaults.standard
        var settings: [String: JSONValue] = [:]
        for key in settingsKeys {
            if let stored = defaults.object(forKey: key), let value = JSONValue(propertyList: stored) {
                settings[key] = value
            }
        }

        var secrets: [String: String]?
        if includeSecrets {
            var found: [String: String] = [:]
            for account in secretAccounts(providerIDs: providers.map(\.id), mcpServerIDs: mcpServers.map(\.id)) {
                if let value = try KeychainStore.value(for: account) { found[account] = value }
            }
            secrets = found
        }

        return BackupArchive(
            appVersion: appVersion,
            providers: providers.map(\.backupRecord),
            assistants: try context.fetch(FetchDescriptor<Assistant>(sortBy: [SortDescriptor(\.sortIndex)])).map(\.backupRecord),
            quickPhrases: try context.fetch(FetchDescriptor<QuickPhrase>(sortBy: [SortDescriptor(\.sortIndex)])).map(\.backupRecord),
            mcpServers: mcpServers.map(\.backupRecord),
            conversations: try context.fetch(FetchDescriptor<Conversation>(sortBy: [SortDescriptor(\.createdAt)])).map(\.backupRecord),
            memories: try context.fetch(FetchDescriptor<MemoryEntry>(sortBy: [SortDescriptor(\.createdAt)])).map(\.backupRecord),
            worldBooks: try context.fetch(FetchDescriptor<WorldBook>(sortBy: [SortDescriptor(\.sortIndex)])).map(\.backupRecord),
            instructions: try context.fetch(FetchDescriptor<PromptInstruction>(sortBy: [SortDescriptor(\.sortIndex)])).map(\.backupRecord),
            skills: try SkillStore.all().map { skill in
                var files: [String: Data] = [:]
                for path in WorkspaceFileSystem(root: skill.folder).allFiles() {
                    files[path] = try Data(contentsOf: skill.folder.appendingPathComponent(path))
                }
                return BackupArchive.Skill(folder: skill.id, isEnabled: skill.isEnabled, files: files)
            },
            settings: settings,
            secrets: secrets
        )
    }

    // MARK: - Restoring

    /// Before replacing, post `parloWillReplaceData` and give windows a moment
    /// to close the chats that are about to be deleted.
    /// Returns how many chats and other items were added.
    @discardableResult
    static func restore(_ archive: BackupArchive, mode: RestoreMode, in context: ModelContext) throws -> (chats: Int, other: Int) {
        if mode == .replace {
            try deleteEverything(in: context, keepingSecretsOf: archive)
        }

        func existing<T: PersistentModel>(_ type: T.Type, _ id: KeyPath<T, UUID>) throws -> Set<UUID> {
            guard mode == .merge else { return [] }
            return Set(try context.fetch(FetchDescriptor<T>()).map { $0[keyPath: id] })
        }

        var added = (chats: 0, other: 0)
        func insert(_ model: some PersistentModel) {
            context.insert(model)
            added.other += 1
        }

        let providerIDs = try existing(Provider.self, \.id)
        for record in archive.providers where !providerIDs.contains(record.id) {
            insert(Provider(record))
        }
        let assistantIDs = try existing(Assistant.self, \.id)
        for record in archive.assistants where !assistantIDs.contains(record.id) {
            insert(Assistant(record))
        }
        let phraseIDs = try existing(QuickPhrase.self, \.id)
        for record in archive.quickPhrases where !phraseIDs.contains(record.id) {
            insert(QuickPhrase(record))
        }
        let serverIDs = try existing(MCPServer.self, \.id)
        for record in archive.mcpServers where !serverIDs.contains(record.id) {
            insert(MCPServer(record))
        }
        let memoryIDs = try existing(MemoryEntry.self, \.id)
        for record in archive.memories where !memoryIDs.contains(record.id) {
            insert(MemoryEntry(record))
        }
        let bookIDs = try existing(WorldBook.self, \.id)
        for record in archive.worldBooks where !bookIDs.contains(record.id) {
            insert(WorldBook(record))
        }
        let instructionIDs = try existing(PromptInstruction.self, \.id)
        for record in archive.instructions where !instructionIDs.contains(record.id) {
            insert(PromptInstruction(record))
        }
        let conversationIDs = try existing(Conversation.self, \.id)
        var attachmentIDs = try existing(MessageAttachment.self, \.id)
        for record in archive.conversations where !conversationIDs.contains(record.id) {
            insertConversation(record, skippingAttachments: &attachmentIDs, in: context)
            added.chats += 1
        }
        try context.save()

        restoreSettings(archive.settings, mode: mode)
        if let secrets = archive.secrets {
            try restoreSecrets(secrets, of: archive, mode: mode, in: context)
        }
        added.other += try restoreSkills(archive.skills, mode: mode)
        return added
    }

    private static func insertConversation(_ record: BackupArchive.Conversation, skippingAttachments attachmentIDs: inout Set<UUID>, in context: ModelContext) {
        let conversation = Conversation(record)
        context.insert(conversation)
        for item in record.draftAttachments where attachmentIDs.insert(item.id).inserted {
            let attachment = MessageAttachment(item)
            context.insert(attachment)
            attachment.draftConversation = conversation
        }
        for item in record.messages {
            let message = Message(item, in: conversation)
            context.insert(message)
            for attachmentRecord in item.attachments where attachmentIDs.insert(attachmentRecord.id).inserted {
                let attachment = MessageAttachment(attachmentRecord)
                context.insert(attachment)
                attachment.message = message
            }
        }
    }

    /// Deletes every model, and the Keychain items of providers and servers
    /// the backup doesn't bring back.
    private static func deleteEverything(in context: ModelContext, keepingSecretsOf archive: BackupArchive) throws {
        let keptProviders = Set(archive.providers.map(\.id))
        for provider in try context.fetch(FetchDescriptor<Provider>()) {
            if !keptProviders.contains(provider.id) { try? KeychainStore.removeValue(for: provider.keychainAccount) }
            context.delete(provider)
        }
        let keptServers = Set(archive.mcpServers.map(\.id))
        for server in try context.fetch(FetchDescriptor<MCPServer>()) {
            if !keptServers.contains(server.id) { server.removeSecrets() }
            context.delete(server)
        }
        try deleteAll(MessageAttachment.self, in: context)
        try deleteAll(Message.self, in: context)
        try deleteAll(Conversation.self, in: context)
        try deleteAll(Assistant.self, in: context)
        try deleteAll(QuickPhrase.self, in: context)
        try deleteAll(MemoryEntry.self, in: context)
        try deleteAll(WorldBook.self, in: context)
        try deleteAll(PromptInstruction.self, in: context)
        // Saved before inserting, since restored items reuse the same unique IDs.
        try context.save()
    }

    private static func deleteAll<T: PersistentModel>(_ type: T.Type, in context: ModelContext) throws {
        for model in try context.fetch(FetchDescriptor<T>()) {
            context.delete(model)
        }
    }

    private static func restoreSettings(_ settings: [String: JSONValue], mode: RestoreMode) {
        let defaults = UserDefaults.standard
        for key in settingsKeys {
            switch mode {
            case .merge:
                if defaults.object(forKey: key) == nil, let value = settings[key]?.propertyListValue {
                    defaults.set(value, forKey: key)
                }
            case .replace:
                if let value = settings[key]?.propertyListValue {
                    defaults.set(value, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }
        }
    }

    /// Writes the backup's Keychain items, but only accounts this app uses.
    private static func restoreSecrets(_ secrets: [String: String], of archive: BackupArchive, mode: RestoreMode, in context: ModelContext) throws {
        let allowed = Set(secretAccounts(
            providerIDs: try context.fetch(FetchDescriptor<Provider>()).map(\.id),
            mcpServerIDs: try context.fetch(FetchDescriptor<MCPServer>()).map(\.id)
        ))
        for (account, value) in secrets where allowed.contains(account) {
            if mode == .merge, (try? KeychainStore.value(for: account)) ?? nil != nil { continue }
            try KeychainStore.setValue(value, for: account)
        }
    }

    /// Returns how many skills were written.
    private static func restoreSkills(_ skills: [BackupArchive.Skill], mode: RestoreMode) throws -> Int {
        var written = 0
        var disabled = SkillStore.disabledIDs
        if mode == .replace {
            for skill in SkillStore.all() { try? FileManager.default.removeItem(at: skill.folder) }
            disabled = []
        }
        let skillsRoot = WorkspaceFileSystem(root: SkillStore.directory)
        for skill in skills {
            // A backup file can be edited, so every path must stay inside the skills folder.
            guard skill.files[SkillStore.fileName] != nil, !skill.folder.contains("/"), !skill.folder.hasPrefix(".") else { continue }
            let folder = try skillsRoot.url(for: skill.folder)
            if mode == .merge, FileManager.default.fileExists(atPath: folder.path) { continue }
            let files = WorkspaceFileSystem(root: folder)
            for (path, data) in skill.files {
                let url = try files.url(for: path)
                guard url.standardizedFileURL != folder.standardizedFileURL else { continue }
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            }
            if skill.isEnabled { disabled.remove(skill.folder) } else { disabled.insert(skill.folder) }
            written += 1
        }
        UserDefaults.standard.set(disabled.sorted(), forKey: SkillStore.disabledKey)
        return written
    }
}

// MARK: - Records

extension Provider {
    var backupRecord: BackupArchive.Provider {
        .init(
            id: id, name: name, kind: kindRaw, baseURL: baseURL, modelIDs: modelIDs, headersJSON: headersJSON, extraBodyJSON: extraBodyJSON,
            createdAt: createdAt, backgroundResponses: backgroundResponses
        )
    }

    convenience init(_ record: BackupArchive.Provider) {
        self.init(id: record.id, name: record.name, baseURL: record.baseURL, modelIDs: record.modelIDs, createdAt: record.createdAt)
        kindRaw = record.kind
        headersJSON = record.headersJSON
        extraBodyJSON = record.extraBodyJSON
        backgroundResponses = record.backgroundResponses ?? false
    }
}

extension Assistant {
    var backupRecord: BackupArchive.Assistant {
        .init(
            id: id, name: name, emoji: emoji, systemPrompt: systemPrompt, providerID: providerID, modelID: modelID,
            temperature: temperature, topP: topP, maxOutputTokens: maxOutputTokens, contextMessageLimit: contextMessageLimit,
            reasoningEffort: reasoningEffortRaw, toolGroups: toolGroupsRaw, sortIndex: sortIndex, createdAt: createdAt
        )
    }

    convenience init(_ record: BackupArchive.Assistant) {
        self.init(id: record.id, name: record.name, emoji: record.emoji, systemPrompt: record.systemPrompt, createdAt: record.createdAt)
        providerID = record.providerID
        modelID = record.modelID
        temperature = record.temperature
        topP = record.topP
        maxOutputTokens = record.maxOutputTokens
        contextMessageLimit = record.contextMessageLimit
        reasoningEffortRaw = record.reasoningEffort
        toolGroupsRaw = record.toolGroups
        sortIndex = record.sortIndex
    }
}

extension QuickPhrase {
    var backupRecord: BackupArchive.QuickPhrase {
        .init(id: id, title: title, content: content, assistantID: assistantID, sortIndex: sortIndex, createdAt: createdAt)
    }

    convenience init(_ record: BackupArchive.QuickPhrase) {
        self.init(id: record.id, title: record.title, content: record.content, assistantID: record.assistantID, createdAt: record.createdAt)
        sortIndex = record.sortIndex
    }
}

extension MCPServer {
    var backupRecord: BackupArchive.MCPServer {
        .init(id: id, name: name, url: urlString, transport: transportRaw, isEnabled: isEnabled, asksBeforeRunning: asksBeforeRunning, toolsJSON: toolsJSON, createdAt: createdAt)
    }

    convenience init(_ record: BackupArchive.MCPServer) {
        self.init(id: record.id, name: record.name, urlString: record.url, createdAt: record.createdAt)
        transportRaw = record.transport
        isEnabled = record.isEnabled
        asksBeforeRunning = record.asksBeforeRunning
        toolsJSON = record.toolsJSON
    }
}

extension MemoryEntry {
    var backupRecord: BackupArchive.Memory {
        .init(id: id, content: content, createdAt: createdAt, updatedAt: updatedAt)
    }

    convenience init(_ record: BackupArchive.Memory) {
        self.init(id: record.id, content: record.content, createdAt: record.createdAt)
        updatedAt = record.updatedAt
    }
}

extension WorldBook {
    var backupRecord: BackupArchive.WorldBook {
        .init(id: id, name: name, isEnabled: isEnabled, assistantID: assistantID, scanDepth: scanDepth, entries: entries, sortIndex: sortIndex, createdAt: createdAt)
    }

    convenience init(_ record: BackupArchive.WorldBook) {
        self.init(id: record.id, name: record.name, createdAt: record.createdAt)
        isEnabled = record.isEnabled
        assistantID = record.assistantID
        scanDepth = record.scanDepth
        entries = record.entries
        sortIndex = record.sortIndex
    }
}

extension PromptInstruction {
    var backupRecord: BackupArchive.Instruction {
        .init(id: id, title: title, content: content, sortIndex: sortIndex, createdAt: createdAt)
    }

    convenience init(_ record: BackupArchive.Instruction) {
        self.init(id: record.id, title: record.title, content: record.content, createdAt: record.createdAt)
        sortIndex = record.sortIndex
    }
}

extension Conversation {
    var backupRecord: BackupArchive.Conversation {
        .init(
            id: id, title: title, createdAt: createdAt, updatedAt: updatedAt, providerID: providerID, modelID: modelID,
            draft: draft, reasoningEffort: reasoningEffortRaw, isPinned: isPinned, assistantID: assistantID,
            currentLeafID: currentLeafID, summary: summary, summarizedThroughID: summarizedThroughID, toolGroups: toolGroupsRaw,
            instructionIDs: instructionIDsRaw,
            messages: messages.sorted { $0.createdAt < $1.createdAt }.map(\.backupRecord),
            draftAttachments: draftAttachments.ordered.map(\.backupRecord)
        )
    }

    convenience init(_ record: BackupArchive.Conversation) {
        self.init(id: record.id, title: record.title, createdAt: record.createdAt)
        updatedAt = record.updatedAt
        providerID = record.providerID
        modelID = record.modelID
        draft = record.draft
        reasoningEffortRaw = record.reasoningEffort
        isPinned = record.isPinned
        assistantID = record.assistantID
        currentLeafID = record.currentLeafID
        summary = record.summary
        summarizedThroughID = record.summarizedThroughID
        toolGroupsRaw = record.toolGroups
        instructionIDsRaw = record.instructionIDs
    }
}

extension Message {
    var backupRecord: BackupArchive.Message {
        .init(
            id: id, role: role.rawValue, content: content, reasoning: reasoning, modelID: modelID, providerID: providerID,
            errorMessage: errorMessage, inputTokens: inputTokens, outputTokens: outputTokens, cachedInputTokens: cachedInputTokens,
            reasoningTokens: reasoningTokens, createdAt: createdAt, parentID: parentID, toolCallsJSON: toolCallsJSON,
            reasoningSignature: reasoningSignature, translation: translation, attachments: attachments.ordered.map(\.backupRecord)
        )
    }

    convenience init(_ record: BackupArchive.Message, in conversation: Conversation) {
        self.init(id: record.id, role: MessageRole(rawValue: record.role) ?? .user, content: record.content, modelID: record.modelID, createdAt: record.createdAt, conversation: conversation)
        reasoning = record.reasoning
        providerID = record.providerID
        errorMessage = record.errorMessage
        inputTokens = record.inputTokens
        outputTokens = record.outputTokens
        cachedInputTokens = record.cachedInputTokens
        reasoningTokens = record.reasoningTokens
        parentID = record.parentID
        toolCallsJSON = record.toolCallsJSON
        reasoningSignature = record.reasoningSignature
        translation = record.translation
    }
}

extension MessageAttachment {
    var backupRecord: BackupArchive.Attachment {
        .init(id: id, filename: filename, mimeType: mimeType, data: data, extractedText: extractedText, signature: signature, sendsAsText: sendsAsText, createdAt: createdAt)
    }

    convenience init(_ record: BackupArchive.Attachment) {
        self.init(id: record.id, filename: record.filename, mimeType: record.mimeType, data: record.data, extractedText: record.extractedText, signature: record.signature, createdAt: record.createdAt)
        sendsAsText = record.sendsAsText
    }
}

extension BackupArchive {
    /// What the backup holds, such as "12 chats · 3 providers · 2 skills".
    var contentsDescription: String {
        var parts: [String] = []
        func add(_ count: Int, _ text: LocalizedStringResource) {
            if count > 0 { parts.append(String(localized: text)) }
        }
        add(conversations.count, "\(conversations.count) chats")
        add(providers.count, "\(providers.count) providers")
        add(assistants.count, "\(assistants.count) assistants")
        add(memories.count, "\(memories.count) memories")
        add(worldBooks.count + instructions.count, "\(worldBooks.count + instructions.count) world books and instructions")
        add(mcpServers.count, "\(mcpServers.count) MCP servers")
        add(skills.count, "\(skills.count) skills")
        return parts.isEmpty ? String(localized: "No chats or settings") : parts.joined(separator: " · ")
    }
}
