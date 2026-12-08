import Foundation

/// Something that can list models and stream replies: a remote provider or
/// the on-device model.
public protocol ModelClient: Sendable {
    /// The model IDs the provider offers, sorted for display.
    func models() async throws -> [String]
    /// Streams a reply. Cancelling the consuming task cancels the request.
    func stream(_ request: ChatRequest) -> AsyncThrowingStream<StreamEvent, any Error>
    /// Streams the rest of a reply the server kept generating, after
    /// `checkpoint`. Nil when the API can't pick replies up again.
    func resume(from checkpoint: ReplyCheckpoint) -> AsyncThrowingStream<StreamEvent, any Error>?
}

extension ModelClient {
    public func resume(from checkpoint: ReplyCheckpoint) -> AsyncThrowingStream<StreamEvent, any Error>? { nil }

    /// Runs a request to completion and returns only the visible text.
    public func complete(_ request: ChatRequest) async throws -> String {
        var text = ""
        for try await event in stream(request) {
            if case let .text(piece) = event { text += piece }
        }
        return text
    }
}

/// The API dialects Parlo speaks.
public enum ProviderKind: String, Sendable, Codable, CaseIterable, Identifiable {
    case openAIChat
    case openAIResponses
    case anthropic
    case gemini
    case appleOnDevice

    public var id: String { rawValue }

    /// Whether the provider is reached over HTTP at a base URL.
    public var isRemote: Bool { self != .appleOnDevice }

    public var defaultBaseURL: String {
        switch self {
        case .openAIChat, .openAIResponses: "https://api.openai.com/v1"
        case .anthropic: "https://api.anthropic.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta"
        case .appleOnDevice: ""
        }
    }
}

public enum ModelClients {
    /// The client for a provider. `endpoint` is ignored for the on-device model.
    public static func make(kind: ProviderKind, endpoint: ProviderEndpoint, session: URLSession = .shared) -> any ModelClient {
        switch kind {
        case .openAIChat: HTTPModelClient<OpenAIChatCompletions>(endpoint: endpoint, session: session)
        case .openAIResponses: HTTPModelClient<OpenAIResponses>(endpoint: endpoint, session: session)
        case .anthropic: HTTPModelClient<AnthropicMessages>(endpoint: endpoint, session: session)
        case .gemini: HTTPModelClient<GeminiGenerateContent>(endpoint: endpoint, session: session)
        case .appleOnDevice: OnDeviceModelClient()
        }
    }
}

// MARK: - HTTP providers

/// One provider HTTP API: how to build its requests and read its responses.
public protocol WireProtocol: Sendable {
    associatedtype Decoder: StreamDecoding

    static func chatRequest(_ request: ChatRequest, endpoint: ProviderEndpoint) throws -> URLRequest
    static func modelsRequest(endpoint: ProviderEndpoint) -> URLRequest
    static func decodeModels(_ data: Data) throws -> [String]
    static func makeDecoder() -> Decoder
    /// The events of a complete JSON response, for servers that ignore streaming.
    static func decodeResponse(_ data: Data) throws -> [StreamEvent]
    /// Builds an error from a failed response, using the server's own message
    /// when the body carries one.
    static func error(status: Int, body: Data) -> ProviderError
    /// The request that streams the rest of a background response after
    /// `checkpoint`; nil for APIs without background responses.
    static func resumeRequest(from checkpoint: ReplyCheckpoint, endpoint: ProviderEndpoint) -> URLRequest?
    /// The request that stops a background response, so the server doesn't
    /// keep generating a reply the person stopped.
    static func cancelRequest(responseID: String, endpoint: ProviderEndpoint) -> URLRequest?
}

extension WireProtocol {
    public static func error(status: Int, body: Data) -> ProviderError {
        ProviderError.http(status: status, message: ProviderError.message(in: body))
    }

    public static func resumeRequest(from checkpoint: ReplyCheckpoint, endpoint: ProviderEndpoint) -> URLRequest? { nil }
    public static func cancelRequest(responseID: String, endpoint: ProviderEndpoint) -> URLRequest? { nil }
}

/// Turns the server-sent events of one response into stream events. Holds
/// state across events, such as tool-call arguments still streaming in.
public protocol StreamDecoding: Sendable {
    /// The events carried by one server-sent event.
    mutating func decode(_ event: ServerSentEvent) throws -> StreamStep
    /// Events still held back when the stream closes.
    mutating func finish() -> [StreamEvent]
    /// How far a background response has got after the events decoded so
    /// far; nil when the response isn't one.
    var checkpoint: ReplyCheckpoint? { get }
    /// Prepares to decode the rest of a background response after `checkpoint`.
    mutating func resume(after checkpoint: ReplyCheckpoint)
}

extension StreamDecoding {
    public var checkpoint: ReplyCheckpoint? { nil }
    public mutating func resume(after checkpoint: ReplyCheckpoint) {}
}

public struct StreamStep: Sendable, Equatable {
    public var events: [StreamEvent]
    /// True when the server signalled the end of the stream.
    public var isDone: Bool

    public init(events: [StreamEvent] = [], isDone: Bool = false) {
        self.events = events
        self.isDone = isDone
    }

    public static let done = StreamStep(isDone: true)
}

/// A client for any HTTP provider whose wire format is described by `Wire`.
public struct HTTPModelClient<Wire: WireProtocol>: ModelClient {
    public var endpoint: ProviderEndpoint
    private let session: URLSession

    public init(endpoint: ProviderEndpoint, session: URLSession = .shared) {
        self.endpoint = endpoint
        self.session = session
    }

    public func models() async throws -> [String] {
        let (data, response) = try await session.data(for: Wire.modelsRequest(endpoint: endpoint))
        guard let http = response as? HTTPURLResponse else { throw ProviderError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw Wire.error(status: http.statusCode, body: data) }
        return try Wire.decodeModels(data)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public func stream(_ request: ChatRequest) -> AsyncThrowingStream<StreamEvent, any Error> {
        let endpoint = endpoint
        return events(from: nil) { try Wire.chatRequest(request, endpoint: endpoint) }
    }

    public func resume(from checkpoint: ReplyCheckpoint) -> AsyncThrowingStream<StreamEvent, any Error>? {
        guard let request = Wire.resumeRequest(from: checkpoint, endpoint: endpoint) else { return nil }
        return events(from: checkpoint) { request }
    }

    /// How many times a background response is picked up again after its
    /// connection drops, and the pause before each try.
    static var reconnectDelays: [Duration] { [.zero, .seconds(1), .seconds(2), .seconds(4), .seconds(8)] }

    /// Streams the events of `firstRequest`. When the response is a background
    /// one, a dropped connection (or a suspended app's) is picked up again from
    /// the last checkpoint, and stopping the stream stops the response too.
    private func events(
        from initialCheckpoint: ReplyCheckpoint?,
        firstRequest: @escaping @Sendable () throws -> URLRequest
    ) -> AsyncThrowingStream<StreamEvent, any Error> {
        let session = session
        let endpoint = endpoint
        return AsyncThrowingStream { continuation in
            let task = Task {
                var decoder = Wire.makeDecoder()
                if let initialCheckpoint { decoder.resume(after: initialCheckpoint) }
                var isDone = false
                do {
                    var urlRequest = try firstRequest()
                    var retries = Self.reconnectDelays[...]
                    while true {
                        let reported = decoder.checkpoint
                        do {
                            isDone = try await Self.receive(urlRequest, session: session, decoder: &decoder, continuation: continuation)
                            try Task.checkCancellation()
                            // A background response whose connection closed early
                            // is still running on the server.
                            guard !isDone, decoder.checkpoint != nil else { break }
                        } catch {
                            guard !Task.isCancelled, decoder.checkpoint != nil, Self.isConnectionLoss(error) else { throw error }
                        }
                        // Progress since the last try earns a fresh set of retries.
                        if decoder.checkpoint != reported { retries = Self.reconnectDelays[...] }
                        guard let checkpoint = decoder.checkpoint, let delay = retries.popFirst(),
                              let next = Wire.resumeRequest(from: checkpoint, endpoint: endpoint)
                        else { throw URLError(.networkConnectionLost) }
                        try await Task.sleep(for: delay)
                        urlRequest = next
                    }
                    for event in decoder.finish() { continuation.yield(event) }
                    continuation.finish()
                } catch {
                    if Task.isCancelled, !isDone, let checkpoint = decoder.checkpoint,
                       let cancel = Wire.cancelRequest(responseID: checkpoint.responseID, endpoint: endpoint) {
                        // The stopped task can't send requests itself.
                        Task.detached { _ = try? await session.data(for: cancel) }
                    }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Streams one response into `continuation`, adding a `.checkpoint` event
    /// whenever the decoder's checkpoint moves. Returns whether the server
    /// signalled the end of the reply.
    private static func receive(
        _ urlRequest: URLRequest,
        session: URLSession,
        decoder: inout Wire.Decoder,
        continuation: AsyncThrowingStream<StreamEvent, any Error>.Continuation
    ) async throws -> Bool {
        let (bytes, response) = try await session.bytes(for: urlRequest)
        guard let http = response as? HTTPURLResponse else { throw ProviderError.invalidResponse }

        if !(200..<300).contains(http.statusCode) {
            throw Wire.error(status: http.statusCode, body: try await collect(bytes, limit: 64_000))
        }

        if http.value(forHTTPHeaderField: "Content-Type")?.contains("application/json") == true {
            let body = try await collect(bytes, limit: 32_000_000)
            for event in try Wire.decodeResponse(body) {
                continuation.yield(event)
            }
            return true
        }

        var splitter = LineSplitter()
        var parser = ServerSentEventParser()
        func handle(_ event: ServerSentEvent) throws -> Bool {
            let before = decoder.checkpoint
            let step = try decoder.decode(event)
            for event in step.events { continuation.yield(event) }
            if let checkpoint = decoder.checkpoint, checkpoint != before { continuation.yield(.checkpoint(checkpoint)) }
            return step.isDone
        }

        for try await byte in bytes {
            if let line = splitter.push(byte), let event = parser.feed(line: line), try handle(event) {
                return true
            }
        }
        if let line = splitter.flush(), let event = parser.feed(line: line), try handle(event) { return true }
        if let event = parser.finish(), try handle(event) { return true }
        return false
    }

    /// Whether the error means the connection was lost, rather than that the
    /// server refused the request or the stream was stopped.
    private static func isConnectionLoss(_ error: any Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return error.code != .cancelled && error.code != .userAuthenticationRequired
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

// MARK: - Shared decoding helpers

extension JSONValue {
    /// Parses one JSON payload of a stream or response.
    static func payload(_ text: String) throws -> JSONValue {
        do {
            return try JSONValue(parsing: text)
        } catch {
            throw ProviderError.invalidResponse
        }
    }

    static func payload(_ data: Data) throws -> JSONValue {
        do {
            return try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw ProviderError.invalidResponse
        }
    }
}
