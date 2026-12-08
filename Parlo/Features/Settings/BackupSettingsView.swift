import ParloKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Backing up to a file (Files, iCloud Drive) and restoring from one, with
/// links to the WebDAV and S3 servers.
struct BackupSettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @AppStorage(BackupService.includeSecretsKey) private var includeSecrets = false
    @State private var exportFile: BackupFile?
    @State private var isExporting = false
    @State private var isImporting = false
    @State private var isWorking = false
    @State private var pendingRestore: PendingRestore?
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                Button("Export Backup…", systemImage: "square.and.arrow.up") { export() }
                Button("Restore from File…", systemImage: "square.and.arrow.down") { isImporting = true }
            } header: {
                Text("File")
            } footer: {
                Text("Save the backup in Files or iCloud Drive, or restore one made on another device. Chats keep their images and files.")
            }
            .disabled(isWorking)

            Section {
                NavigationLink(value: SettingsRoute.remoteBackup(.webDAV)) {
                    Label("WebDAV", systemImage: "server.rack")
                }
                NavigationLink(value: SettingsRoute.remoteBackup(.s3)) {
                    Label("S3-Compatible Storage", systemImage: "cloud")
                }
            } header: {
                Text("Servers")
            }

            Section {
                Toggle("Include API Keys and Passwords", isOn: $includeSecrets)
            } footer: {
                Text("Anyone who has a backup with keys can use them. Leave this off unless you keep your backups somewhere private. Workspace files aren’t backed up; copy them with the Files app.")
            }
        }
        .navigationTitle("Backup")
        .overlay {
            if isWorking { ProgressView() }
        }
        .fileExporter(
            isPresented: $isExporting,
            item: exportFile,
            contentTypes: [.json],
            defaultFilename: BackupArchive.filename(for: .now)
        ) { result in
            if case let .failure(error) = result { errorMessage = error.localizedDescription }
            exportFile = nil
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.json]) { result in
            switch result {
            case let .success(url): load(url)
            case let .failure(error): errorMessage = error.localizedDescription
            }
        }
        .restoreConfirmation($pendingRestore)
        .alert("Backup Failed", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func export() {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let data = try await BackupService.encodedArchive(in: modelContext, includeSecrets: includeSecrets)
                exportFile = BackupFile(data: data)
                isExporting = true
            } catch {
                errorMessage = BackupService.message(for: error)
            }
        }
    }

    private func load(_ url: URL) {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                pendingRestore = PendingRestore(archive: try await BackupService.decode(data))
            } catch {
                errorMessage = BackupService.message(for: error)
            }
        }
    }
}

/// A backup handed to the file exporter.
nonisolated struct BackupFile: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { $0.data }
    }
}

/// A backup that was read and waits for the person to choose how to restore it.
struct PendingRestore: Identifiable {
    let id = UUID()
    let archive: BackupArchive
}

extension BackupService {
    /// The archive as JSON. Collecting runs here; encoding runs in the background.
    static func encodedArchive(in context: ModelContext, includeSecrets: Bool) async throws -> Data {
        let archive = try makeArchive(in: context, includeSecrets: includeSecrets)
        return try await Task.detached(priority: .userInitiated) { try archive.encoded() }.value
    }

    static func decode(_ data: Data) async throws -> BackupArchive {
        try await Task.detached(priority: .userInitiated) { try BackupArchive.decode(from: data) }.value
    }

    /// Text for an error, in the person's language where Parlo knows it.
    static func message(for error: any Error) -> String {
        switch error {
        case BackupError.newerVersion: String(localized: "This backup was made by a newer version of Parlo. Update Parlo to restore it.")
        case BackupError.notABackup, is DecodingError: String(localized: "This file isn’t a Parlo backup.")
        case RemoteStorageError.invalidURL: String(localized: "The server address is not valid.")
        case RemoteStorageError.unauthorized: String(localized: "The server refused the user name, password or key.")
        case RemoteStorageError.notFound: String(localized: "The file or folder doesn’t exist on the server.")
        case let RemoteStorageError.http(status, message):
            message.map { String(localized: "The server answered with status \(status): \($0)") }
                ?? String(localized: "The server answered with status \(status).")
        default: error.localizedDescription
        }
    }
}

extension View {
    /// Asks whether to add the backup's missing items or replace everything, then restores it.
    func restoreConfirmation(_ pending: Binding<PendingRestore?>) -> some View {
        modifier(RestoreConfirmation(pending: pending))
    }
}

private struct RestoreConfirmation: ViewModifier {
    @Binding var pending: PendingRestore?
    @Environment(\.modelContext) private var modelContext
    @Environment(ChatEngine.self) private var engine
    @State private var outcome: Outcome?

    struct Outcome: Identifiable {
        let id = UUID()
        let title: LocalizedStringResource
        let message: String
    }

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                "Restore Backup?",
                isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                titleVisibility: .visible,
                presenting: pending
            ) { item in
                Button("Add Missing Items") { restore(item.archive, mode: .merge) }
                Button("Replace All Data", role: .destructive) { restore(item.archive, mode: .replace) }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text("Backup from \(item.archive.createdAt.formatted(date: .abbreviated, time: .shortened)): \(item.archive.contentsDescription).\n\nAdding keeps everything on this device. Replacing deletes all chats and settings here first.")
            }
            .alert(item: $outcome) { outcome in
                Alert(title: Text(outcome.title), message: Text(outcome.message))
            }
    }

    private func restore(_ archive: BackupArchive, mode: RestoreMode) {
        guard engine.busyConversationIDs.isEmpty else {
            outcome = Outcome(title: "Can’t Restore Yet", message: String(localized: "Stop the replies in progress, then try again."))
            return
        }
        Task {
            if mode == .replace {
                // Windows close the chats they show before those chats are deleted.
                NotificationCenter.default.post(name: .parloWillReplaceData, object: nil)
                try? await Task.sleep(for: .milliseconds(300))
            }
            do {
                let added = try BackupService.restore(archive, mode: mode, in: modelContext)
                _ = Assistant.defaultAssistant(in: modelContext)
                let message = switch mode {
                case .replace: String(localized: "This device now has what the backup has: \(archive.contentsDescription).")
                case .merge where added.chats + added.other == 0: String(localized: "Everything in this backup is already on this device.")
                case .merge: String(localized: "Added \(added.chats) chats and \(added.other) other items.")
                }
                outcome = Outcome(title: "Backup Restored", message: message)
            } catch {
                outcome = Outcome(title: "Restore Failed", message: BackupService.message(for: error))
            }
        }
    }
}

// MARK: - Servers

enum RemoteBackupKind: String, Hashable {
    case webDAV
    case s3
}

enum RemoteBackupSettings {
    static let webDAVURLKey = "backup.webdav.url"
    static let webDAVUsernameKey = "backup.webdav.username"
    static let webDAVPasswordAccount = "backup.webdav.password"
    static let s3EndpointKey = "backup.s3.endpoint"
    static let s3RegionKey = "backup.s3.region"
    static let s3BucketKey = "backup.s3.bucket"
    static let s3PrefixKey = "backup.s3.prefix"
    static let s3AccessKeyIDKey = "backup.s3.accessKeyID"
    static let s3PathStyleKey = "backup.s3.pathStyle"
    static let s3SecretAccount = "backup.s3.secret"

    static func secret(_ account: String) -> String {
        ((try? KeychainStore.value(for: account)) ?? nil) ?? ""
    }

    static func setSecret(_ value: String, for account: String) {
        if value.isEmpty {
            try? KeychainStore.removeValue(for: account)
        } else {
            try? KeychainStore.setValue(value, for: account)
        }
    }

    /// The configured server, or nil when something it needs is missing.
    static func storage(for kind: RemoteBackupKind) -> (any RemoteStorage)? {
        let defaults = UserDefaults.standard
        func text(_ key: String) -> String { defaults.string(forKey: key)?.trimmingCharacters(in: .whitespaces) ?? "" }
        switch kind {
        case .webDAV:
            guard let folder = WebDAVConfiguration.folderURL(from: text(webDAVURLKey)) else { return nil }
            return WebDAVClient(configuration: WebDAVConfiguration(folderURL: folder, username: text(webDAVUsernameKey), password: secret(webDAVPasswordAccount)))
        case .s3:
            let bucket = text(s3BucketKey), accessKeyID = text(s3AccessKeyIDKey), secretKey = secret(s3SecretAccount)
            guard !bucket.isEmpty, !accessKeyID.isEmpty, !secretKey.isEmpty,
                  let endpoint = S3Configuration.endpoint(from: text(s3EndpointKey), region: text(s3RegionKey)) else { return nil }
            return S3Client(configuration: S3Configuration(
                endpoint: endpoint, region: text(s3RegionKey), bucket: bucket, prefix: text(s3PrefixKey),
                accessKeyID: accessKeyID, secretAccessKey: secretKey, usesPathStyle: defaults.bool(forKey: s3PathStyleKey)
            ))
        }
    }
}

/// One backup server: its settings, a button to back up now, and the backups on it.
struct RemoteBackupView: View {
    let kind: RemoteBackupKind
    @Environment(\.modelContext) private var modelContext
    @AppStorage(BackupService.includeSecretsKey) private var includeSecrets = false
    @AppStorage(RemoteBackupSettings.webDAVURLKey) private var webDAVURL = ""
    @AppStorage(RemoteBackupSettings.webDAVUsernameKey) private var webDAVUsername = ""
    @AppStorage(RemoteBackupSettings.s3EndpointKey) private var s3Endpoint = ""
    @AppStorage(RemoteBackupSettings.s3RegionKey) private var s3Region = ""
    @AppStorage(RemoteBackupSettings.s3BucketKey) private var s3Bucket = ""
    @AppStorage(RemoteBackupSettings.s3PrefixKey) private var s3Prefix = ""
    @AppStorage(RemoteBackupSettings.s3AccessKeyIDKey) private var s3AccessKeyID = ""
    @AppStorage(RemoteBackupSettings.s3PathStyleKey) private var s3PathStyle = false
    @State private var secret = ""
    @State private var files: [RemoteFile]?
    @State private var isWorking = false
    @State private var status: String?
    @State private var errorMessage: String?
    @State private var pendingRestore: PendingRestore?
    @State private var pendingDelete: RemoteFile?

    private var secretAccount: String {
        kind == .webDAV ? RemoteBackupSettings.webDAVPasswordAccount : RemoteBackupSettings.s3SecretAccount
    }

    var body: some View {
        Form {
            switch kind {
            case .webDAV: webDAVFields
            case .s3: s3Fields
            }

            Section {
                Button("Back Up Now", systemImage: "arrow.up.circle") { backUp() }
                Button("Check Connection", systemImage: "arrow.clockwise") { Task { await refresh() } }
            } footer: {
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                } else if let status {
                    Text(status)
                }
            }
            .disabled(isWorking)

            if let files {
                Section("Backups on Server") {
                    if files.isEmpty {
                        Text("No backups yet.").foregroundStyle(.secondary)
                    }
                    ForEach(files) { file in
                        Button { download(file) } label: {
                            RemoteFileRow(file: file)
                        }
                        .tint(.primary)
                        .swipeActions {
                            Button("Delete", role: .destructive) { pendingDelete = file }
                        }
                    }
                }
                .disabled(isWorking)
            }
        }
        .navigationTitle(kind == .webDAV ? "WebDAV" : "S3-Compatible Storage")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if isWorking { ProgressView() }
        }
        .onAppear { secret = RemoteBackupSettings.secret(secretAccount) }
        .onChange(of: secret) { RemoteBackupSettings.setSecret(secret, for: secretAccount) }
        .task { if RemoteBackupSettings.storage(for: kind) != nil { await refresh() } }
        .restoreConfirmation($pendingRestore)
        .confirmationDialog(
            "Delete Backup?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { file in
            Button("Delete", role: .destructive) { delete(file) }
        } message: { file in
            Text("“\(file.name)” will be deleted from the server.")
        }
    }

    private var webDAVFields: some View {
        Section {
            TextField("Folder URL", text: $webDAVURL, prompt: Text(verbatim: "https://dav.example.com/Parlo"))
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("User Name", text: $webDAVUsername)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Password", text: $secret)
                .textContentType(.password)
        } footer: {
            Text("Backups go in this folder, which is created if needed. Nextcloud, Synology and most WebDAV services work; some need an app password.")
        }
    }

    private var s3Fields: some View {
        Section {
            TextField("Endpoint", text: $s3Endpoint, prompt: Text(verbatim: "s3.us-east-1.amazonaws.com"))
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Region", text: $s3Region, prompt: Text(verbatim: "us-east-1"))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Bucket", text: $s3Bucket)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Folder", text: $s3Prefix, prompt: Text(verbatim: "parlo/"))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Access Key ID", text: $s3AccessKeyID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Secret Access Key", text: $secret)
            Toggle("Path-Style Addresses", isOn: $s3PathStyle)
        } footer: {
            Text("Works with Amazon S3, Cloudflare R2, MinIO and other S3-compatible services. Leave the endpoint empty for Amazon S3. Self-hosted servers usually need path-style addresses.")
        }
    }

    private func storage() throws -> any RemoteStorage {
        guard let storage = RemoteBackupSettings.storage(for: kind) else { throw RemoteBackupError.incomplete }
        return storage
    }

    private func run(_ work: @escaping () async throws -> Void) {
        isWorking = true
        errorMessage = nil
        Task {
            defer { isWorking = false }
            do {
                try await work()
            } catch let error as RemoteBackupError {
                errorMessage = error.message
            } catch {
                errorMessage = BackupService.message(for: error)
            }
        }
    }

    private func refresh() async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            let listed = try await storage().list().filter { BackupArchive.isBackupFilename($0.name) }
            files = listed.sorted { $0.name > $1.name }
            status = String(localized: "Connected.")
        } catch let error as RemoteBackupError {
            errorMessage = error.message
        } catch {
            errorMessage = BackupService.message(for: error)
        }
    }

    private func backUp() {
        run {
            let storage = try storage()
            let data = try await BackupService.encodedArchive(in: modelContext, includeSecrets: includeSecrets)
            let name = BackupArchive.filename(for: .now)
            try await storage.upload(data, name: name)
            await refresh()
            status = String(localized: "Backed up as \(name).")
        }
    }

    private func download(_ file: RemoteFile) {
        run {
            let data = try await storage().download(name: file.name)
            pendingRestore = PendingRestore(archive: try await BackupService.decode(data))
        }
    }

    private func delete(_ file: RemoteFile) {
        run {
            try await storage().delete(name: file.name)
            files?.removeAll { $0.name == file.name }
        }
    }
}

private enum RemoteBackupError: Error {
    case incomplete

    var message: String {
        String(localized: "Fill in the server address and sign-in details first.")
    }
}

private struct RemoteFileRow: View {
    let file: RemoteFile

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                if let modified = file.modified {
                    Text(modified, format: .dateTime.year().month().day().hour().minute())
                } else {
                    Text(file.name)
                }
                if file.modified != nil {
                    Text(file.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let size = file.size {
                Text(Int64(size), format: .byteCount(style: .file))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }
}
