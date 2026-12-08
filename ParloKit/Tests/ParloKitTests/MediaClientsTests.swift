import Foundation
import Synchronization
import Testing
@testable import ParloKit

struct MediaClientsTests {
    // MARK: - Images

    @Test func buildsImageRequests() throws {
        let request = ImageGenerationClient.request(
            prompt: "A cat", model: "gpt-image-2", size: "1024x1024", count: 2, endpoint: testEndpoint
        )
        #expect(request.url?.absoluteString == "https://api.example.com/v1/images/generations")
        #expect(request.httpMethod == "POST")
        #expect(request.timeoutInterval == 180)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        // GPT image models reject `response_format` and always return base64.
        #expect(try jsonBody(request) == ["model": "gpt-image-2", "prompt": "A cat", "n": 2, "size": "1024x1024"])

        let dallE = ImageGenerationClient.request(prompt: "A cat", model: "dall-e-3", size: nil, count: 1, endpoint: testEndpoint)
        #expect(try jsonBody(dallE) == ["model": "dall-e-3", "prompt": "A cat", "n": 1, "response_format": "b64_json"])
    }

    @Test func appliesCustomHeadersButNotExtraBody() throws {
        let endpoint = ProviderEndpoint(
            baseURL: testEndpoint.baseURL,
            apiKey: "sk-test",
            headers: ["Authorization": "Bearer proxy", "X-Team": "parlo"],
            extraBody: ["reasoning": ["effort": "high"]]
        )
        let image = ImageGenerationClient.request(prompt: "A cat", model: "gpt-image-2", size: nil, count: 1, endpoint: endpoint)
        let speech = SpeechSynthesisClient.request(text: "Hi", model: "tts", voice: "alloy", format: "mp3", endpoint: endpoint)
        let transcription = TranscriptionClient.request(
            audio: Data(), filename: "a.m4a", mimeType: "audio/mp4", model: "whisper-1", language: nil,
            boundary: "B", endpoint: endpoint
        )
        for request in [image, speech, transcription] {
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer proxy")
            #expect(request.value(forHTTPHeaderField: "X-Team") == "parlo")
        }
        #expect(try jsonBody(image)["reasoning"] == nil)
        #expect(try jsonBody(speech)["reasoning"] == nil)

        let keyless = ProviderEndpoint(baseURL: testEndpoint.baseURL, apiKey: "")
        let unauthorized = ImageGenerationClient.request(prompt: "A cat", model: "m", size: nil, count: 1, endpoint: keyless)
        #expect(unauthorized.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func decodesImageResponses() throws {
        let body = Data("""
            {"created":1,"output_format":"jpeg","data":[
            {"b64_json":"\(tinyPNGBase64)"},
            {"url":"https://files.example.com/a.png"},
            {"url":"data:image/png;base64,AQID"},
            {"revised_prompt":"nothing else"}]}
            """.utf8)
        let response = try ImageGenerationClient.decode(body)
        #expect(response.sources == [
            .bytes(tinyPNG), .url(URL(string: "https://files.example.com/a.png")!), .bytes(Data([1, 2, 3])),
        ])
        #expect(response.mimeType == "image/jpeg")
        #expect(try ImageGenerationClient.decode(Data(#"{"data":[{"b64_json":"AQID"}],"output_format":"svg"}"#.utf8)).mimeType
            == "image/svg+xml")

        #expect(throws: ProviderError.invalidResponse) {
            try ImageGenerationClient.decode(Data(#"{"created":1,"data":[]}"#.utf8))
        }
        #expect(throws: ProviderError.api(message: "Your request was rejected by the safety system.")) {
            try ImageGenerationClient.decode(Data(#"{"error":{"message":"Your request was rejected by the safety system."}}"#.utf8))
        }
    }

    @Test func typesAndNamesGeneratedImagesFromTheirBytes() {
        func image(_ bytes: [UInt8], _ declared: String? = nil) -> (String, String) {
            let attachment = ChatAttachment.generatedImage(Data(bytes), mimeType: declared, number: 3)
            return (attachment.mimeType, attachment.filename)
        }
        let png = [UInt8](tinyPNG)
        #expect(image(png, "image/jpeg") == ("image/png", "image-3.png"))
        #expect(image([0xFF, 0xD8, 0xFF, 0xDB]) == ("image/jpeg", "image-3.jpg"))
        #expect(image(Array("RIFF\u{0}\u{0}\u{0}\u{0}WEBPVP8 ".utf8)) == ("image/webp", "image-3.webp"))
        #expect(image(Array("GIF89a".utf8) + [0, 0]) == ("image/gif", "image-3.gif"))
        #expect(image(Array("<?xml version=\"1.0\"?><svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8)) == ("image/svg+xml", "image-3.svg"))
        // Unknown bytes: the declared type, if it is an image type, else PNG.
        #expect(image([1, 2, 3], "image/avif") == ("image/avif", "image-3.avif"))
        #expect(image([1, 2, 3], "application/octet-stream") == ("image/png", "image-3.png"))
        #expect(image([1, 2, 3]) == ("image/png", "image-3.png"))
    }

    @Test func decodesDataURLs() throws {
        let base64 = try #require(ChatAttachment.decodeDataURL("data:image/png;base64,\(tinyPNGBase64)"))
        #expect(base64.mimeType == "image/png")
        #expect(base64.data == tinyPNG)
        let svg = try #require(ChatAttachment.decodeDataURL("data:image/svg+xml,%3Csvg%2F%3E"))
        #expect(svg.mimeType == "image/svg+xml")
        #expect(svg.data == Data("<svg/>".utf8))
        #expect(ChatAttachment.decodeDataURL("data:;base64,AQID")?.mimeType == nil)
        #expect(ChatAttachment.decodeDataURL("https://example.com/a.png") == nil)
        #expect(ChatAttachment.decodeDataURL("data:image/png;base64,") == nil)
    }

    @Test func generatesImagesAndDownloadsURLsWithoutTheKey() async throws {
        let stub = Stub { request, _ in
            switch request.url?.path() {
            case "/v1/images/generations":
                let fileURL = "https://\(request.url!.host()!)/files/cat"
                return .json(#"{"data":[{"b64_json":"\#(tinyPNGBase64)"},{"url":"\#(fileURL)"}]}"#)
            case "/files/cat":
                return Stub.Reply(status: 200, headers: ["Content-Type": "application/octet-stream"], body: Data([0xFF, 0xD8, 0xFF, 0xE0]))
            default:
                return Stub.Reply(status: 404, headers: [:], body: Data())
            }
        }
        let client = ImageGenerationClient(endpoint: stub.endpoint, session: stub.session)
        let images = try await client.generate(prompt: "Two cats", model: "dall-e-2", count: 2)
        #expect(images == [
            ChatAttachment(mimeType: "image/png", filename: "image-1.png", data: tinyPNG),
            ChatAttachment(mimeType: "image/jpeg", filename: "image-2.jpg", data: Data([0xFF, 0xD8, 0xFF, 0xE0])),
        ])
        let requests = stub.requests
        #expect(requests.count == 2)
        #expect(requests.first?.request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(requests.last?.request.httpMethod == "GET")
        #expect(requests.last?.request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(requests.last?.request.value(forHTTPHeaderField: "X-Team") == nil)
    }

    // MARK: - Speech

    @Test func buildsSpeechRequest() throws {
        let request = SpeechSynthesisClient.request(
            text: "Hello there", model: "gpt-4o-mini-tts", voice: "coral", format: "wav", endpoint: testEndpoint
        )
        #expect(request.url?.absoluteString == "https://api.example.com/v1/audio/speech")
        #expect(request.httpMethod == "POST")
        #expect(request.timeoutInterval == 60)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(try jsonBody(request) == [
            "model": "gpt-4o-mini-tts", "input": "Hello there", "voice": "coral", "response_format": "wav",
        ])
    }

    @Test func synthesizesSpeech() async throws {
        let audio = Data("RIFF....WAVEfmt ".utf8)
        let stub = Stub { request, body in
            let input = (try? JSONValue(parsing: String(decoding: body, as: UTF8.self)))?["input"]?.stringValue
            if input == "fail" { return .json(#"{"error":{"message":"Voice not found"}}"#) }
            return Stub.Reply(status: 200, headers: ["Content-Type": "audio/wav"], body: audio)
        }
        let client = SpeechSynthesisClient(endpoint: stub.endpoint, session: stub.session)
        #expect(try await client.synthesize("Hello", model: "tts-1", voice: "alloy") == audio)
        await #expect(throws: ProviderError.api(message: "Voice not found")) {
            try await client.synthesize("fail", model: "tts-1", voice: "alloy")
        }
        let body = try JSONValue(parsing: String(decoding: try #require(stub.requests.first?.body), as: UTF8.self))
        #expect(body["response_format"] == "mp3")
    }

    // MARK: - Transcription

    @Test func buildsMultipartTranscriptionRequest() throws {
        let request = TranscriptionClient.request(
            audio: Data("AUDIO".utf8), filename: "memo \"1\".m4a", mimeType: "audio/mp4", model: "gpt-4o-transcribe",
            language: "zh", boundary: "BOUNDARY", endpoint: testEndpoint
        )
        #expect(request.url?.absoluteString == "https://api.example.com/v1/audio/transcriptions")
        #expect(request.httpMethod == "POST")
        #expect(request.timeoutInterval == 120)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=BOUNDARY")
        let expected = [
            "--BOUNDARY",
            "Content-Disposition: form-data; name=\"model\"",
            "",
            "gpt-4o-transcribe",
            "--BOUNDARY",
            "Content-Disposition: form-data; name=\"response_format\"",
            "",
            "json",
            "--BOUNDARY",
            "Content-Disposition: form-data; name=\"language\"",
            "",
            "zh",
            "--BOUNDARY",
            "Content-Disposition: form-data; name=\"file\"; filename=\"memo %221%22.m4a\"",
            "Content-Type: audio/mp4",
            "",
            "AUDIO",
            "--BOUNDARY--",
            "",
        ].joined(separator: "\r\n")
        #expect(String(decoding: try #require(request.httpBody), as: UTF8.self) == expected)

        let detected = TranscriptionClient.request(
            audio: Data(), filename: "a.wav", mimeType: "audio/wav", model: "whisper-1", language: nil,
            boundary: "B", endpoint: testEndpoint
        )
        #expect(!String(decoding: try #require(detected.httpBody), as: UTF8.self).contains("language"))
    }

    @Test func decodesTranscriptions() throws {
        #expect(try TranscriptionClient.decode(Data(#"{"text":" Hello world. ","usage":{"type":"duration","seconds":2}}"#.utf8))
            == "Hello world.")
        #expect(throws: ProviderError.invalidResponse) { try TranscriptionClient.decode(Data(#"{"segments":[]}"#.utf8)) }
        #expect(throws: ProviderError.invalidResponse) { try TranscriptionClient.decode(Data("Hello world.".utf8)) }
        #expect(throws: ProviderError.api(message: "Audio file is too short")) {
            try TranscriptionClient.decode(Data(#"{"error":{"message":"Audio file is too short"}}"#.utf8))
        }
    }

    @Test func transcribesAudio() async throws {
        let stub = Stub { _, _ in .json(#"{"text":"This is a test."}"#) }
        let client = TranscriptionClient(endpoint: stub.endpoint, session: stub.session)
        let text = try await client.transcribe(Data("AUDIO".utf8), filename: "a.m4a", mimeType: "audio/mp4", model: "whisper-1")
        #expect(text == "This is a test.")
        let sent = try #require(stub.requests.first)
        #expect(sent.request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=ParloBoundary-") == true)
        #expect(String(decoding: sent.body, as: UTF8.self).contains("filename=\"a.m4a\"\r\nContent-Type: audio/mp4\r\n\r\nAUDIO\r\n"))
    }

    // MARK: - Errors

    @Test func reportsServerErrorsWithTheirMessage() async {
        let stub = Stub { _, _ in
            Stub.Reply(status: 401, headers: ["Content-Type": "application/json"], body: Data(#"{"error":{"message":"Invalid API key"}}"#.utf8))
        }
        let expected = ProviderError.http(status: 401, message: "Invalid API key")
        await #expect(throws: expected) {
            try await ImageGenerationClient(endpoint: stub.endpoint, session: stub.session).generate(prompt: "p", model: "m")
        }
        await #expect(throws: expected) {
            try await SpeechSynthesisClient(endpoint: stub.endpoint, session: stub.session).synthesize("t", model: "m", voice: "v")
        }
        await #expect(throws: expected) {
            try await TranscriptionClient(endpoint: stub.endpoint, session: stub.session)
                .transcribe(Data(), filename: "a.wav", mimeType: "audio/wav", model: "m")
        }
    }
}

// MARK: - Stubbed network

/// Answers requests to its own host with a handler, and records them. Each
/// stub has a unique host, so tests running in parallel do not interfere.
private struct Stub {
    struct Reply: Sendable {
        var status: Int
        var headers: [String: String]
        var body: Data

        static func json(_ text: String) -> Reply {
            Reply(status: 200, headers: ["Content-Type": "application/json"], body: Data(text.utf8))
        }
    }

    typealias Handler = @Sendable (URLRequest, Data) -> Reply

    let host = "stub-\(UUID().uuidString.lowercased()).test"
    let session: URLSession

    var endpoint: ProviderEndpoint {
        ProviderEndpoint(baseURL: URL(string: "https://\(host)/v1")!, apiKey: "sk-test", headers: ["X-Team": "parlo"])
    }

    var requests: [(request: URLRequest, body: Data)] {
        StubURLProtocol.recorded.withLock { $0[host] ?? [] }
    }

    init(_ handler: @escaping Handler) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        session = URLSession(configuration: configuration)
        StubURLProtocol.handlers.withLock { [host] in $0[host] = handler }
    }
}

private final class StubURLProtocol: URLProtocol {
    static let handlers = Mutex<[String: Stub.Handler]>([:])
    static let recorded = Mutex<[String: [(request: URLRequest, body: Data)]]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = request
        let body = request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
        guard let url = request.url, let host = url.host(), let handler = Self.handlers.withLock({ $0[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        Self.recorded.withLock { $0[host, default: []].append((request, body)) }
        let reply = handler(request, body)
        let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
