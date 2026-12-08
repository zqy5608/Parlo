import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// The `+` menu of the input bar: photos, camera and files.
struct AttachMenu: View {
    let onPhotos: () -> Void
    let onCamera: () -> Void
    let onFiles: () -> Void

    var body: some View {
        Menu {
            Button("Photo Library", systemImage: "photo.on.rectangle", action: onPhotos)
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("Take Photo", systemImage: "camera", action: onCamera)
            }
            Button("Choose File", systemImage: "folder", action: onFiles)
        } label: {
            Label("Attach", systemImage: "plus")
                .labelStyle(.iconOnly)
                .frame(minWidth: 24, minHeight: 24)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
    }
}

/// Attachments waiting in the input bar, each with a remove button.
struct DraftAttachmentStrip: View {
    let attachments: [MessageAttachment]
    let isImporting: Bool
    let onRemove: (MessageAttachment) -> Void
    let onRecognizeText: (MessageAttachment) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(attachments) { attachment in
                    AttachmentTile(attachment: attachment, side: 64)
                        .overlay(alignment: .topTrailing) {
                            Button("Remove", systemImage: "xmark.circle.fill") { onRemove(attachment) }
                                .labelStyle(.iconOnly)
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.6))
                                .font(.title3)
                                .padding(2)
                                .buttonStyle(.plain)
                        }
                        .contextMenu {
                            if attachment.isImage {
                                Toggle(isOn: Binding(
                                    get: { attachment.sendsAsText },
                                    set: { _ in onRecognizeText(attachment) }
                                )) {
                                    Label("Send as Text", systemImage: "text.viewfinder")
                                }
                            }
                            Button("Remove", systemImage: "trash", role: .destructive) { onRemove(attachment) }
                        }
                }
                if isImporting {
                    ProgressView()
                        .frame(width: 64, height: 64)
                        .background(.quaternary, in: .rect(cornerRadius: 12))
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
        }
        .scrollIndicators(.hidden)
    }
}

/// A square preview of an attachment: the image, or the file's icon and name.
struct AttachmentTile: View {
    let attachment: MessageAttachment
    let side: CGFloat

    var body: some View {
        Group {
            if attachment.isImage {
                AttachmentImage(attachment: attachment, maxSide: side * 3)
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .clipped()
                    .overlay(alignment: .bottomLeading) {
                        if attachment.sendsAsText {
                            Image(systemName: "text.viewfinder")
                                .font(.caption.weight(.semibold))
                                .padding(4)
                                .background(.thinMaterial, in: .circle)
                                .padding(4)
                        }
                    }
            } else {
                VStack(spacing: 4) {
                    Image(systemName: attachment.symbolName)
                        .font(.title2)
                        .foregroundStyle(.tint)
                    Text(verbatim: attachment.filename)
                        .font(.caption2)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 4)
                }
                .frame(width: side, height: side)
                .background(.quaternary.opacity(0.6))
            }
        }
        .clipShape(.rect(cornerRadius: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: attachment.filename))
    }
}

/// An attachment's image, decoded at a bounded size off the main thread.
struct AttachmentImage: View {
    let attachment: MessageAttachment
    let maxSide: CGFloat

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable()
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .task(id: attachment.id) {
            let data = attachment.data
            let side = maxSide
            image = await Task.detached(priority: .userInitiated) {
                guard let full = UIImage(data: data) else { return nil }
                let scale = min(1, side / max(full.size.width, full.size.height, 1))
                return full.preparingThumbnail(of: CGSize(width: full.size.width * scale, height: full.size.height * scale)) ?? full
            }.value
        }
    }
}

/// The attachments of a sent message. Tapping one opens it in Quick Look.
struct MessageAttachmentList: View {
    let attachments: [MessageAttachment]
    var alignment: HorizontalAlignment = .leading
    /// Larger tiles for images a model produced.
    var isGenerated = false

    @State private var previewURL: URL?
    @State private var recognizedText: RecognizedText?

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(attachments) { attachment in
                Button {
                    previewURL = attachment.temporaryFileURL()
                } label: {
                    if isGenerated, attachment.isImage {
                        AttachmentImage(attachment: attachment, maxSide: 1024)
                            .scaledToFit()
                            .frame(maxWidth: 320, maxHeight: 320)
                            .clipShape(.rect(cornerRadius: 14))
                    } else {
                        AttachmentTile(attachment: attachment, side: 96)
                    }
                }
                .buttonStyle(.plain)
                .contextMenu {
                    AttachmentMenuItems(attachment: attachment) { text in
                        recognizedText = RecognizedText(text: text)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment == .trailing ? .trailing : .leading)
        .quickLookPreview($previewURL)
        .sheet(item: $recognizedText) { item in
            RecognizedTextSheet(text: item.text)
        }
    }
}

private struct RecognizedText: Identifiable {
    let id = UUID()
    let text: String
}

private struct AttachmentMenuItems: View {
    let attachment: MessageAttachment
    let onRecognized: (String) -> Void

    var body: some View {
        if attachment.isImage {
            Button("Copy Image", systemImage: "doc.on.doc") {
                UIPasteboard.general.image = UIImage(data: attachment.data)
            }
            Button("Recognize Text", systemImage: "text.viewfinder") {
                let data = attachment.data
                Task {
                    let text = (try? await AttachmentImporter.recognizeText(in: data)) ?? ""
                    onRecognized(text)
                }
            }
        } else if let text = attachment.extractedText, !text.isEmpty {
            Button("Copy Text", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = text
            }
        }
        if let url = attachment.temporaryFileURL() {
            ShareLink(item: url) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        }
    }
}

private struct RecognizedTextSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text.isEmpty ? String(localized: "No text found in this image.") : text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("Recognized Text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if !text.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Copy", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = text
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Takes a photo with the camera.
struct CameraPicker: UIViewControllerRepresentable {
    let onCapture: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker

        init(parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onCapture(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

extension MessageAttachment {
    var symbolName: String {
        guard let type = contentType else { return "doc" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        if type.conforms(to: .sourceCode) || type.conforms(to: .json) { return "chevron.left.forwardslash.chevron.right" }
        if type.conforms(to: .text) { return "doc.text" }
        return "doc"
    }

    /// The attachment written to a temporary file, for Quick Look and sharing.
    func temporaryFileURL() -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Attachments/\(id.uuidString)", isDirectory: true)
        let url = folder.appendingPathComponent(filename.isEmpty ? "file" : filename)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }
}
