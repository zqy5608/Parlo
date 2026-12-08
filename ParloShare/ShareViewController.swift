import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Parlo's entry in the share sheet: shows what is being shared and saves it
/// for the app, which opens it as a new chat.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let model = ShareModel()
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let host = UIHostingController(rootView: ShareView(
            model: model,
            onCancel: { [weak self] in self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled)) },
            onDone: { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) }
        ))
        addChild(host)
        view.addSubview(host.view)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.didMove(toParent: self)
        Task { await model.load(items) }
    }
}

struct SharedFile: Identifiable {
    let id = UUID()
    var name: String
    var data: Data
    var type: UTType

    var symbol: String {
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        return "doc"
    }
}

@Observable
final class ShareModel {
    /// The same limit the app applies to attachments.
    static let maxFileSize = 25 * 1024 * 1024

    var text = ""
    var files: [SharedFile] = []
    /// Files left out because they were too large or couldn't be read.
    var skipped: [String] = []
    var isLoading = true
    var errorMessage: String?

    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty }

    func load(_ items: [NSExtensionItem]) async {
        var pieces: [String] = []
        for item in items {
            if let content = item.attributedContentText?.string, !content.isEmpty { pieces.append(content) }
            for provider in item.attachments ?? [] {
                await load(provider, into: &pieces)
            }
        }
        // Apps often send a page's address both as text and as a link.
        var seen: Set<String> = []
        text = pieces.filter { seen.insert($0).inserted }.joined(separator: "\n\n")
        isLoading = false
    }

    private func load(_ provider: NSItemProvider, into pieces: inout [String]) async {
        let name = provider.suggestedName
        do {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                let (url, data) = try await Self.item(.fileURL, from: provider) { item -> (URL, Data)? in
                    guard let url = item as? URL else { return nil }
                    return (url, try Data(contentsOf: url))
                }
                add(name: url.lastPathComponent, type: UTType(filenameExtension: url.pathExtension) ?? .data, data: data)
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                pieces.append(try await Self.item(.url, from: provider) { ($0 as? URL)?.absoluteString })
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                pieces.append(try await Self.item(.plainText, from: provider) { item in
                    (item as? String) ?? (item as? NSAttributedString)?.string ?? (item as? Data).map { String(decoding: $0, as: UTF8.self) }
                })
            } else if let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .data) }) {
                let data = try await Self.fileData(of: type, from: provider)
                let filename = [name ?? String(localized: "File"), type.preferredFilenameExtension].compactMap(\.self).joined(separator: ".")
                add(name: filename, type: type, data: data)
            }
        } catch {
            skipped.append(name ?? String(localized: "An item"))
        }
    }

    private func add(name: String, type: UTType, data: Data) {
        guard data.count <= Self.maxFileSize else {
            skipped.append(name)
            return
        }
        files.append(SharedFile(name: name, data: data, type: type))
    }

    /// Saves the item for the app. Returns false and shows why if it can't.
    func save() -> Bool {
        do {
            try ShareInbox.add(text: text, files: files.map { (name: $0.name, data: $0.data) })
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// The item the provider holds for `type`, converted inside the callback
    /// because the provider's objects can't leave it.
    private static func item<T: Sendable>(_ type: UTType, from provider: NSItemProvider, _ convert: @escaping @Sendable (Any?) throws -> T?) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier) { item, error in
                do {
                    guard let value = try convert(item) else { throw error ?? CocoaError(.fileReadUnknown) }
                    continuation.resume(returning: value)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Reads the file the provider hands over; it is deleted once the callback returns.
    private static func fileData(of type: UTType, from provider: NSItemProvider) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(for: type, openInPlace: false) { url, _, error in
                guard let url else { return continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
                continuation.resume(with: Result { try Data(contentsOf: url) })
            }
        }
    }
}

struct ShareView: View {
    @Bindable var model: ShareModel
    let onCancel: () -> Void
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                if model.isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                } else {
                    Section {
                        TextField("Message", text: $model.text, axis: .vertical)
                            .lineLimit(3...12)
                    }
                    if !model.files.isEmpty {
                        Section("Files") {
                            ForEach(model.files) { file in
                                Label(file.name, systemImage: file.symbol)
                            }
                        }
                    }
                    Section {
                        if let errorMessage = model.errorMessage {
                            Text(errorMessage)
                                .foregroundStyle(.red)
                        }
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(model.skipped, id: \.self) { name in
                                Text("“\(name)” was left out: it is larger than 25 MB or couldn’t be read.")
                            }
                            Text("Parlo opens this as a new chat the next time you open the app.")
                        }
                    }
                }
            }
            .navigationTitle("Parlo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add to Parlo") {
                        if model.save() { onDone() }
                    }
                    .disabled(model.isLoading || model.isEmpty)
                }
            }
        }
    }
}
