import ParloKit
import UIKit
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceSettingsView: View {
    var body: some View {
        Form {
            Section {
                NavigationLink {
                    WorkspaceFolderView(path: "")
                } label: {
                    Label("Files", systemImage: "folder")
                }
            } footer: {
                Text("In chats with Workspace switched on in the tools menu, the model can read, write and search these files and run JavaScript on them. You also find them in the Files app under Parlo › Workspace.")
            }
            RemoteShellSection()
        }
        .navigationTitle("Workspace")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One folder of the workspace.
struct WorkspaceFolderView: View {
    let path: String

    @State private var entries: [Entry] = []
    @State private var isImporting = false
    @State private var isNamingFolder = false
    @State private var newFolderName = ""
    @State private var errorMessage: String?

    struct Entry: Identifiable, Hashable {
        let name: String
        let path: String
        let isFolder: Bool
        let size: Int
        let modified: Date?
        var id: String { path }
    }

    private var workspace: WorkspaceFileSystem { Workspace.fileSystem }

    var body: some View {
        List {
            ForEach(entries) { entry in
                NavigationLink {
                    if entry.isFolder {
                        WorkspaceFolderView(path: entry.path)
                    } else {
                        WorkspaceFileView(path: entry.path)
                    }
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: entry.name)
                            if !entry.isFolder {
                                Text(Int64(entry.size), format: .byteCount(style: .file))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: entry.isFolder ? "folder" : "doc.text")
                    }
                }
            }
            .onDelete { offsets in
                for index in offsets {
                    do {
                        try workspace.delete(entries[index].path)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                reload()
            }
        }
        .overlay {
            if entries.isEmpty {
                ContentUnavailableView(
                    "No Files",
                    systemImage: "folder",
                    description: Text("Add files here, or ask a model with Workspace switched on to create them.")
                )
            }
        }
        .navigationTitle(path.isEmpty ? String(localized: "Workspace") : (path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("Add", systemImage: "plus") {
                    Button("Add Files…", systemImage: "doc.badge.plus") { isImporting = true }
                    Button("New Folder", systemImage: "folder.badge.plus") {
                        newFolderName = ""
                        isNamingFolder = true
                    }
                }
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            importFiles(result)
        }
        .alert("New Folder", isPresented: $isNamingFolder) {
            TextField("Name", text: $newFolderName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                let name = newFolderName.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return }
                do {
                    try workspace.makeDirectory(path.isEmpty ? name : path + "/" + name)
                } catch {
                    errorMessage = error.localizedDescription
                }
                reload()
            }
        }
        .alert(
            "Something Went Wrong",
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }),
            presenting: errorMessage
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .onAppear(perform: reload)
        .refreshable { reload() }
    }

    private func reload() {
        guard let folder = try? workspace.url(for: path),
              let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles])
        else {
            entries = []
            return
        }
        entries = urls.map { url in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return Entry(
                name: url.lastPathComponent,
                path: path.isEmpty ? url.lastPathComponent : path + "/" + url.lastPathComponent,
                isFolder: workspace.isDirectory(url),
                size: values?.fileSize ?? 0,
                modified: values?.contentModificationDate
            )
        }
        .sorted { lhs, rhs in
            lhs.isFolder != rhs.isFolder ? lhs.isFolder : lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private func importFiles(_ result: Result<[URL], any Error>) {
        do {
            let folder = try workspace.url(for: path)
            for url in try result.get() {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                let destination = folder.appendingPathComponent(url.lastPathComponent)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: url, to: destination)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        reload()
    }
}

/// A workspace file's text, or a note when it isn't text.
struct WorkspaceFileView: View {
    let path: String
    @State private var text: String?
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            if let text {
                Text(verbatim: text.isEmpty ? " " : text)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            } else if let errorMessage {
                ContentUnavailableView("Can’t Show This File", systemImage: "doc.questionmark", description: Text(errorMessage))
            }
        }
        .navigationTitle((path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let url = try? Workspace.fileSystem.url(for: path) {
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: url)
                }
            }
        }
        .task {
            do {
                text = try Workspace.fileSystem.readText(path)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// Settings of the remote shell: the server, the login and its key.
struct RemoteShellSection: View {
    @AppStorage(RemoteShell.enabledKey) private var isEnabled = false
    @AppStorage(RemoteShell.hostKey) private var host = ""
    @AppStorage(RemoteShell.portKey) private var port = 22
    @AppStorage(RemoteShell.usernameKey) private var username = ""
    @AppStorage(RemoteShell.knownHostKeyKey) private var knownHostKey = ""
    @State private var password = ""
    @State private var privateKey = ""
    @State private var isPastingKey = false
    @State private var pastedKey = ""
    @State private var isTesting = false
    @State private var testResult: String?
    @State private var errorMessage: String?
    @State private var hasLoaded = false

    private var publicKeyLine: String? {
        guard !privateKey.isEmpty else { return nil }
        return try? SSHKeys.publicKeyLine(fromOpenSSH: privateKey)
    }

    var body: some View {
        Section {
            Toggle("Remote Shell", isOn: $isEnabled)
        } footer: {
            Text("Lets models in chats with Workspace switched on run commands on your own computer or server over SSH. Each command asks for your approval first.")
        }
        .onAppear(perform: load)

        if isEnabled {
            Section("Server") {
                TextField("Host", text: $host, prompt: Text(verbatim: "192.168.1.10"))
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: host) { knownHostKey = "" }
                LabeledContent("Port") {
                    TextField("Port", value: $port, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                }
                TextField("User Name", text: $username)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password", text: $password, prompt: Text("Optional with a key"))
                    .textContentType(.password)
                    .onChange(of: password) { save(password, for: RemoteShell.passwordAccount) }
            }

            Section {
                if let publicKeyLine {
                    Text(verbatim: publicKeyLine)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(4)
                    Button("Copy Public Key", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = publicKeyLine
                    }
                }
                Button(privateKey.isEmpty ? "Generate Key" : "Generate New Key", systemImage: "key") {
                    setPrivateKey(SSHKeys.generateEd25519().privateKey)
                }
                Button("Use Existing Private Key…", systemImage: "doc.text") {
                    pastedKey = ""
                    isPastingKey = true
                }
                if !privateKey.isEmpty {
                    Button("Remove Key", role: .destructive) { setPrivateKey("") }
                }
            } header: {
                Text("Key")
            } footer: {
                Text("Add the public key to ~/.ssh/authorized_keys on the server to log in without a password. Ed25519 and ECDSA keys work; RSA keys and keys with a passphrase don’t.")
            }

            Section {
                Button {
                    test()
                } label: {
                    HStack {
                        Text("Test Connection")
                        if isTesting {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(isTesting || host.isEmpty || username.isEmpty)
                if let testResult {
                    Text(verbatim: testResult)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                if !knownHostKey.isEmpty {
                    LabeledContent("Server Key") {
                        Text(verbatim: SSHKeys.fingerprint(of: knownHostKey) ?? knownHostKey)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                    Button("Forget Server Key", role: .destructive) { knownHostKey = "" }
                }
            } footer: {
                Text("Parlo saves the server’s key the first time it connects and refuses to connect if the key changes.")
            }
            .sheet(isPresented: $isPastingKey) {
                PrivateKeyPasteSheet(text: $pastedKey) { setPrivateKey($0) }
            }
            .alert(
                "Something Went Wrong",
                isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }),
                presenting: errorMessage
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message)
            }
        }
    }

    private func load() {
        guard !hasLoaded else { return }
        hasLoaded = true
        password = (try? KeychainStore.value(for: RemoteShell.passwordAccount)) ?? ""
        privateKey = (try? KeychainStore.value(for: RemoteShell.privateKeyAccount)) ?? ""
    }

    private func save(_ value: String, for account: String) {
        guard hasLoaded else { return }
        do {
            try KeychainStore.setValue(value, for: account)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func setPrivateKey(_ key: String) {
        if !key.isEmpty {
            do {
                _ = try SSHKeys.privateKey(fromOpenSSH: key)
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
        privateKey = key
        save(key, for: RemoteShell.privateKeyAccount)
    }

    private func test() {
        isTesting = true
        testResult = nil
        Task {
            defer { isTesting = false }
            do {
                let result = try await RemoteShell.run("uname -a 2>/dev/null || ver", timeout: .seconds(20))
                knownHostKey = UserDefaults.standard.string(forKey: RemoteShell.knownHostKeyKey) ?? ""
                testResult = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? String(localized: "Connected.") : result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct PrivateKeyPasteSheet: View {
    @Binding var text: String
    let onUse: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Private Key", text: $text, prompt: Text(verbatim: "-----BEGIN OPENSSH PRIVATE KEY-----"), axis: .vertical)
                        .font(.caption.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(6...20)
                } footer: {
                    Text("Stored in the Keychain on this device.")
                }
            }
            .navigationTitle("Private Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use Key") {
                        onUse(text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n")
                        dismiss()
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
