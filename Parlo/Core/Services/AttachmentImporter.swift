import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// A picked file prepared for sending: images resized, documents read as text.
nonisolated struct ImportedFile: Sendable {
    var filename: String
    var mimeType: String
    var data: Data
    var extractedText: String?
}

/// Reads photos and files picked in the input bar. Heavy work runs off the
/// main actor.
nonisolated enum AttachmentImporter {
    static let maxFileSize = 25 * 1024 * 1024
    /// Longest image side sent to a model; larger images only cost tokens.
    static let maxImageSide = 2048
    /// Longest document text kept, so one file can't fill the context.
    static let maxDocumentCharacters = 200_000
    /// Scanned PDFs are recognized page by page, up to this many pages.
    static let maxRecognizedPages = 30

    enum ImportError: LocalizedError {
        case tooLarge(String)
        case unsupported(String)
        case unreadable(String)
        case locked(String)

        var errorDescription: String? {
            switch self {
            case let .tooLarge(name): String(localized: "“\(name)” is larger than 25 MB.")
            case let .unsupported(name): String(localized: "Parlo can’t read “\(name)”. Try an image, a PDF or a text file.")
            case let .unreadable(name): String(localized: "“\(name)” couldn’t be read.")
            case let .locked(name): String(localized: "“\(name)” is protected with a password.")
            }
        }
    }

    /// Reads a file from the file picker, which may sit outside the sandbox.
    static func importFile(at url: URL) async throws -> ImportedFile {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey])
        if let size = values?.fileSize, size > maxFileSize { throw ImportError.tooLarge(name) }
        guard let data = try? Data(contentsOf: url) else { throw ImportError.unreadable(name) }
        let type = values?.contentType ?? UTType(filenameExtension: url.pathExtension) ?? .data
        return try await prepare(data, filename: name, type: type)
    }

    static func prepare(_ data: Data, filename: String, type: UTType) async throws -> ImportedFile {
        guard data.count <= maxFileSize else { throw ImportError.tooLarge(filename) }
        if type.conforms(to: .image) { return try image(data, filename: filename) }
        if type.conforms(to: .pdf) { return try await pdf(data, filename: filename) }
        if let text = text(from: data, type: type) {
            return ImportedFile(
                filename: filename,
                mimeType: type.preferredMIMEType ?? "text/plain",
                data: data,
                extractedText: clipped(text)
            )
        }
        throw ImportError.unsupported(filename)
    }

    // MARK: - Images

    /// Keeps small JPEG, PNG, GIF and WebP images as they are; anything else
    /// is turned upright, scaled to `maxImageSide` and saved as JPEG (or PNG
    /// when it came as PNG, to keep transparency).
    static func image(_ data: Data, filename: String) throws -> ImportedFile {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0
        else { throw ImportError.unreadable(filename) }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let sourceType = (CGImageSourceGetType(source) as String?).flatMap(UTType.init)
        let longestSide = max(width, height)

        let keptTypes: [UTType] = [.jpeg, .png, .gif, .webP]
        if let sourceType, keptTypes.contains(sourceType), longestSide <= maxImageSide, orientation == 1,
           data.count <= 5 * 1024 * 1024, let mimeType = sourceType.preferredMIMEType {
            return ImportedFile(filename: filename, mimeType: mimeType, data: data)
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(longestSide, 1), maxImageSide),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ImportError.unreadable(filename)
        }
        let outputType: UTType = sourceType == .png ? .png : .jpeg
        guard let encoded = encode(image, as: outputType) else { throw ImportError.unreadable(filename) }
        let base = (filename as NSString).deletingPathExtension
        let name = (base.isEmpty ? "image" : base) + "." + (outputType.preferredFilenameExtension ?? "jpg")
        return ImportedFile(filename: name, mimeType: outputType.preferredMIMEType ?? "image/jpeg", data: encoded)
    }

    static func encode(_ image: CGImage, as type: UTType) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    // MARK: - Documents

    /// A PDF's text layer, or the recognized text of its pages when it has
    /// none, such as a scan.
    static func pdf(_ data: Data, filename: String) async throws -> ImportedFile {
        guard let document = PDFDocument(data: data) else { throw ImportError.unreadable(filename) }
        if document.isLocked { throw ImportError.locked(filename) }
        var text = (document.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // A real text layer has more than a few stray characters per page.
        if text.count < 16 * max(document.pageCount, 1) {
            var pages: [String] = []
            for index in 0..<min(document.pageCount, maxRecognizedPages) {
                try Task.checkCancellation()
                guard let page = document.page(at: index), let image = render(page) else { continue }
                let pageText = (try? await recognizeText(in: image)) ?? ""
                if !pageText.isEmpty { pages.append(pageText) }
            }
            let recognized = pages.joined(separator: "\n\n")
            if recognized.count > text.count { text = recognized }
        }
        guard !text.isEmpty else { throw ImportError.unreadable(filename) }
        return ImportedFile(filename: filename, mimeType: "application/pdf", data: data, extractedText: clipped(text))
    }

    private static func render(_ page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        let scale = min(2, 2000 / max(bounds.width, bounds.height, 1))
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        return page.thumbnail(of: size, for: .mediaBox).cgImage
    }

    /// Text files, source code, JSON, CSV, Markdown, RTF and HTML. Files
    /// with an unknown type count as text when they decode as UTF-8 without
    /// NUL bytes.
    static func text(from data: Data, type: UTType) -> String? {
        if type.conforms(to: .rtf) || type.conforms(to: .html) {
            let documentType: NSAttributedString.DocumentType = type.conforms(to: .rtf) ? .rtf : .html
            if let string = try? NSAttributedString(
                data: data,
                options: [.documentType: documentType, .characterEncoding: String.Encoding.utf8.rawValue],
                documentAttributes: nil
            ).string {
                return string
            }
        }
        let looksTextual = type.conforms(to: .text) || type.conforms(to: .sourceCode) || type.conforms(to: .json)
            || type.conforms(to: .xml) || type == .data || type.isDynamic
        guard looksTextual, !data.prefix(8192).contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))))
    }

    static func clipped(_ text: String) -> String {
        guard text.count > maxDocumentCharacters else { return text }
        return String(text.prefix(maxDocumentCharacters)) + "\n[…]"
    }

    // MARK: - Text recognition

    /// Recognizes text in an image with Vision, on device.
    static func recognizeText(in image: CGImage) async throws -> String {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let supported = Set(request.supportedRecognitionLanguages.map(\.maximalIdentifier))
        let preferred = (Locale.preferredLanguages + ["en-US"])
            .map { Locale.Language(identifier: $0) }
            .filter { supported.contains($0.maximalIdentifier) }
        if !preferred.isEmpty { request.recognitionLanguages = preferred }
        let observations = try await request.perform(on: image, orientation: nil)
        return observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// Recognizes text in encoded image data.
    static func recognizeText(in data: Data) async throws -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 4096,
              ] as CFDictionary)
        else { throw ImportError.unreadable("image") }
        return try await recognizeText(in: image)
    }
}
