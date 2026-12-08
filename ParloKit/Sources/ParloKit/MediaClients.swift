import Foundation

// Clients for the OpenAI-compatible media endpoints: image generation, speech
// and transcription. They use a provider's base URL, key and custom headers
// the way the chat adapters do, but not its extra body, which is meant for
// chat requests.

/// Generates images with `POST {base}/images/generations`.
public struct ImageGenerationClient: Sendable {
    public var endpoint: ProviderEndpoint
    private let session: URLSession

    public init(endpoint: ProviderEndpoint, session: URLSession = .shared) {
        self.endpoint = endpoint
        self.session = session
    }

    /// Generates `count` images for a prompt. `size` is passed as given, such
    /// as `1024x1024`; nil leaves the model's default. Returns the images as
    /// attachments named `image-1.png` and so on, typed from their bytes.
    public func generate(prompt: String, model: String, size: String? = nil, count: Int = 1) async throws -> [ChatAttachment] {
        let request = Self.request(prompt: prompt, model: model, size: size, count: count, endpoint: endpoint)
        let (data, _) = try await MediaHTTP.send(request, session: session)
        let response = try Self.decode(data)
        var images: [ChatAttachment] = []
        for (index, source) in response.sources.enumerated() {
            let bytes = switch source {
            case let .bytes(bytes): bytes
            case let .url(url): try await download(url)
            }
            images.append(.generatedImage(bytes, mimeType: response.mimeType, number: index + 1))
        }
        return images
    }

    static let timeout: TimeInterval = 180

    static func request(prompt: String, model: String, size: String?, count: Int, endpoint: ProviderEndpoint) -> URLRequest {
        var body: [String: JSONValue] = [
            "model": .string(model),
            "prompt": .string(prompt),
            "n": .number(Double(max(1, count))),
        ]
        if let size, !size.isEmpty { body["size"] = .string(size) }
        // DALL·E returns URLs unless asked for base64. GPT image models always
        // return base64 and reject `response_format`.
        if model.lowercased().contains("dall-e") { body["response_format"] = "b64_json" }
        return MediaHTTP.jsonRequest(path: "images/generations", body: .object(body), timeout: timeout, endpoint: endpoint)
    }

    enum Source: Equatable {
        case bytes(Data)
        case url(URL)
    }

    /// The images of a response, as decoded bytes or URLs still to fetch, and
    /// the type the response names in `output_format`, used only when the
    /// bytes do not identify themselves.
    static func decode(_ data: Data) throws -> (sources: [Source], mimeType: String?) {
        let json = try JSONValue.payload(data)
        try MediaHTTP.throwIfError(json)
        let sources: [Source] = (json["data"]?.arrayValue ?? []).compactMap { item in
            if let base64 = item["b64_json"]?.stringValue,
               let bytes = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) {
                return .bytes(bytes)
            }
            guard let text = item["url"]?.stringValue else { return nil }
            if let decoded = ChatAttachment.decodeDataURL(text) { return .bytes(decoded.data) }
            return URL(string: text).map(Source.url)
        }
        guard !sources.isEmpty else { throw ProviderError.invalidResponse }
        let format = json["output_format"]?.stringValue?.lowercased()
        return (sources, format.map { $0 == "svg" ? "image/svg+xml" : "image/\($0 == "jpg" ? "jpeg" : $0)" })
    }

    /// Fetches an image the API returned as a URL. The URL points at storage
    /// outside the API, so the key and custom headers are not sent with it.
    private func download(_ url: URL) async throws -> Data {
        let (data, _) = try await MediaHTTP.send(URLRequest(url: url, timeoutInterval: Self.timeout), session: session)
        return data
    }
}

/// Turns text into speech with `POST {base}/audio/speech`.
public struct SpeechSynthesisClient: Sendable {
    public var endpoint: ProviderEndpoint
    private let session: URLSession

    public init(endpoint: ProviderEndpoint, session: URLSession = .shared) {
        self.endpoint = endpoint
        self.session = session
    }

    /// Returns the audio in `format`, such as `mp3`, `wav` or `opus`.
    public func synthesize(_ text: String, model: String, voice: String, format: String = "mp3") async throws -> Data {
        let request = Self.request(text: text, model: model, voice: voice, format: format, endpoint: endpoint)
        let (data, response) = try await MediaHTTP.send(request, session: session)
        // A JSON body is an error some servers send with status 200.
        if response.value(forHTTPHeaderField: "Content-Type")?.contains("application/json") == true,
           let json = try? JSONValue.payload(data) {
            try MediaHTTP.throwIfError(json)
        }
        guard !data.isEmpty else { throw ProviderError.invalidResponse }
        return data
    }

    static let timeout: TimeInterval = 60

    static func request(text: String, model: String, voice: String, format: String, endpoint: ProviderEndpoint) -> URLRequest {
        let body: JSONValue = [
            "model": .string(model),
            "input": .string(text),
            "voice": .string(voice),
            "response_format": .string(format),
        ]
        return MediaHTTP.jsonRequest(path: "audio/speech", body: body, timeout: timeout, endpoint: endpoint)
    }
}

/// Turns speech into text with a multipart `POST {base}/audio/transcriptions`.
public struct TranscriptionClient: Sendable {
    public var endpoint: ProviderEndpoint
    private let session: URLSession

    public init(endpoint: ProviderEndpoint, session: URLSession = .shared) {
        self.endpoint = endpoint
        self.session = session
    }

    /// Returns the transcribed text. `language` is an ISO-639-1 code such as
    /// `en`; nil lets the model detect it.
    public func transcribe(_ audio: Data, filename: String, mimeType: String, model: String, language: String? = nil) async throws -> String {
        let request = Self.request(
            audio: audio, filename: filename, mimeType: mimeType, model: model, language: language,
            boundary: "ParloBoundary-\(UUID().uuidString)", endpoint: endpoint
        )
        let (data, _) = try await MediaHTTP.send(request, session: session)
        return try Self.decode(data)
    }

    static let timeout: TimeInterval = 120

    static func request(
        audio: Data, filename: String, mimeType: String, model: String, language: String?,
        boundary: String, endpoint: ProviderEndpoint
    ) -> URLRequest {
        var form = MultipartForm(boundary: boundary)
        form.addField("model", model)
        // `json` is the one format every transcription model supports.
        form.addField("response_format", "json")
        if let language, !language.isEmpty { form.addField("language", language) }
        form.addFile("file", filename: filename, mimeType: mimeType, data: audio)

        var request = MediaHTTP.postRequest(path: "audio/transcriptions", timeout: timeout, endpoint: endpoint)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.finished()
        MediaHTTP.authorize(&request, with: endpoint)
        return request
    }

    /// `{"text": "..."}`.
    static func decode(_ data: Data) throws -> String {
        let json = try JSONValue.payload(data)
        try MediaHTTP.throwIfError(json)
        guard let text = json["text"]?.stringValue else { throw ProviderError.invalidResponse }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Images from models

extension ChatAttachment {
    /// An image a model produced, named `image-<number>.<extension>`. The type
    /// comes from the bytes when they identify it, else from `mimeType`, else
    /// PNG.
    static func generatedImage(_ data: Data, mimeType: String? = nil, number: Int, signature: String? = nil) -> ChatAttachment {
        let declared = mimeType.flatMap { $0.hasPrefix("image/") ? $0 : nil }
        let type = imageType(of: data) ?? declared ?? "image/png"
        let fileExtension = switch type {
        case "image/jpeg": "jpg"
        case "image/svg+xml": "svg"
        case "image/": "png"
        default: String(type.dropFirst("image/".count))
        }
        return ChatAttachment(mimeType: type, filename: "image-\(number).\(fileExtension)", data: data, signature: signature)
    }

    /// The image type a file's first bytes identify: PNG, JPEG, WebP, GIF or
    /// SVG.
    static func imageType(of data: Data) -> String? {
        let bytes = [UInt8](data.prefix(16))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if bytes.count >= 12, bytes.starts(with: Array("RIFF".utf8)), Array(bytes[8..<12]) == Array("WEBP".utf8) {
            return "image/webp"
        }
        if bytes.starts(with: Array("GIF87a".utf8)) || bytes.starts(with: Array("GIF89a".utf8)) { return "image/gif" }
        let head = String(decoding: data.prefix(256), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if head.hasPrefix("<svg") || (head.hasPrefix("<?xml") && head.contains("<svg")) { return "image/svg+xml" }
        return nil
    }

    /// The type and bytes of a `data:` URL, base64 or percent-encoded.
    static func decodeDataURL(_ text: String) -> (mimeType: String?, data: Data)? {
        guard text.hasPrefix("data:"), let comma = text.firstIndex(of: ",") else { return nil }
        let meta = text[text.index(text.startIndex, offsetBy: 5)..<comma]
        let payload = String(text[text.index(after: comma)...])
        let mimeType = meta.split(separator: ";", omittingEmptySubsequences: false).first.map(String.init).flatMap { $0.isEmpty ? nil : $0 }
        let data = meta.hasSuffix(";base64")
            ? Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
            : payload.removingPercentEncoding.map { Data($0.utf8) }
        guard let data, !data.isEmpty else { return nil }
        return (mimeType, data)
    }

    /// Whether a model ID names a chat model that can answer with images,
    /// such as `gemini-2.5-flash-image`, `google/gemini-3-pro-image-preview`
    /// or `gemini-nano-banana-2.1`.
    static func isImageOutputModel(_ model: String) -> Bool {
        let id = model.lowercased()
        return id.contains("image") || id.contains("nano-banana")
    }
}

// MARK: - Private

enum MediaHTTP {
    static func postRequest(path: String, timeout: TimeInterval, endpoint: ProviderEndpoint) -> URLRequest {
        var request = endpoint.getRequest(path: path)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        return request
    }

    static func jsonRequest(path: String, body: JSONValue, timeout: TimeInterval, endpoint: ProviderEndpoint) -> URLRequest {
        var request = postRequest(path: path, timeout: timeout, endpoint: endpoint)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.jsonString.utf8)
        authorize(&request, with: endpoint)
        return request
    }

    /// The key as a bearer token, then the person's headers, which win.
    static func authorize(_ request: inout URLRequest, with endpoint: ProviderEndpoint) {
        if !endpoint.apiKey.isEmpty {
            request.setValue("Bearer \(endpoint.apiKey)", forHTTPHeaderField: "Authorization")
        }
        endpoint.applyCustomHeaders(to: &request)
    }

    /// Sends a request; a non-success status throws with the server's message.
    static func send(_ request: URLRequest, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw ProviderError.http(status: http.statusCode, message: ProviderError.message(in: data))
        }
        return (data, http)
    }

    /// `{"error": {"message": "..."}}` or `{"error": "..."}` in a 200 response.
    static func throwIfError(_ json: JSONValue) throws {
        guard let error = json["error"], error != .null else { return }
        throw ProviderError.api(message: error["message"]?.stringValue ?? error.stringValue ?? "Unknown error")
    }
}

/// A `multipart/form-data` body.
struct MultipartForm {
    let boundary: String
    private var body = Data()

    init(boundary: String) {
        self.boundary = boundary
    }

    mutating func addField(_ name: String, _ value: String) {
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(Self.quoted(name))\"\r\n\r\n\(value)\r\n")
    }

    mutating func addFile(_ name: String, filename: String, mimeType: String, data: Data) {
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"\(Self.quoted(name))\"; filename=\"\(Self.quoted(filename))\"\r\n")
        append("Content-Type: \(mimeType.isEmpty ? "application/octet-stream" : Self.quoted(mimeType))\r\n\r\n")
        body.append(data)
        append("\r\n")
    }

    func finished() -> Data {
        body + Data("--\(boundary)--\r\n".utf8)
    }

    private mutating func append(_ text: String) {
        body.append(Data(text.utf8))
    }

    /// A header parameter value with quotes and line breaks escaped, as
    /// browsers do, so a file name cannot break the form.
    private static func quoted(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\"", with: "%22")
            .replacingOccurrences(of: "\r", with: "%0D")
            .replacingOccurrences(of: "\n", with: "%0A")
    }
}
