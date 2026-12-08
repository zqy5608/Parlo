import Foundation

/// Talks to any server that implements the OpenAI Chat Completions API.
public struct OpenAICompatibleClient: Sendable {
    public var endpoint: ProviderEndpoint
    private let session: URLSession

    public init(endpoint: ProviderEndpoint, session: URLSession = .shared) {
        self.endpoint = endpoint
        self.session = session
    }

    /// Lists the model IDs the server offers.
    public func models() async throws -> [String] {
        let (data, response) = try await session.data(for: OpenAIChatCompletions.modelsRequest(endpoint: endpoint))
        try Self.checkStatus(response, body: data)
        return try OpenAIChatCompletions.decodeModels(data)
    }

    /// Streams a reply. Cancelling the consuming task cancels the request.
    public func streamChat(model: String, messages: [ChatMessage]) -> AsyncThrowingStream<StreamEvent, any Error> {
        let session = session
        let endpoint = endpoint
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try OpenAIChatCompletions.chatRequest(endpoint: endpoint, model: model, messages: messages)
                    let (bytes, response) = try await session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else { throw ProviderError.invalidResponse }

                    if !(200..<300).contains(http.statusCode) {
                        throw OpenAIChatCompletions.error(status: http.statusCode, body: try await Self.collect(bytes, limit: 64_000))
                    }

                    if http.value(forHTTPHeaderField: "Content-Type")?.contains("application/json") == true {
                        let body = try await Self.collect(bytes, limit: 16_000_000)
                        for event in try OpenAIChatCompletions.decodeCompletion(body) {
                            continuation.yield(event)
                        }
                        continuation.finish()
                        return
                    }

                    var splitter = LineSplitter()
                    var parser = ServerSentEventParser()
                    func handle(_ line: String) throws -> Bool {
                        guard let event = parser.feed(line: line) else { return false }
                        return try Self.yield(event, to: continuation)
                    }

                    streaming: for try await byte in bytes {
                        if let line = splitter.push(byte), try handle(line) { break streaming }
                    }
                    if let line = splitter.flush() { _ = try handle(line) }
                    if let event = parser.finish() { _ = try Self.yield(event, to: continuation) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Runs a request to completion and returns only the visible text.
    public func complete(model: String, messages: [ChatMessage]) async throws -> String {
        var text = ""
        for try await event in streamChat(model: model, messages: messages) {
            if case let .text(piece) = event { text += piece }
        }
        return text
    }

    // MARK: - Private

    /// Yields the events of one server-sent event; returns true at `[DONE]`.
    private static func yield(
        _ event: ServerSentEvent,
        to continuation: AsyncThrowingStream<StreamEvent, any Error>.Continuation
    ) throws -> Bool {
        switch try OpenAIChatCompletions.decodeChunk(event.data) {
        case .done:
            return true
        case let .events(events):
            for event in events { continuation.yield(event) }
            return false
        }
    }

    private static func checkStatus(_ response: URLResponse, body: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw ProviderError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw OpenAIChatCompletions.error(status: http.statusCode, body: body)
        }
    }

    private static func collect(_ bytes: URLSession.AsyncBytes, limit: Int) async throws -> Data {
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count >= limit { break }
        }
        return data
    }
}
