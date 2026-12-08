import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's on-device model through the Foundation Models framework: no key,
/// no network, available where Apple Intelligence is on.
public struct OnDeviceModelClient: ModelClient {
    public static let modelID = "apple-on-device"

    /// The on-device model's context window is small (a few thousand tokens),
    /// so only the most recent history that fits this many characters is sent.
    static let historyCharacterBudget = 8_000

    public init() {}

    public enum Availability: Sendable, Equatable {
        case available
        case deviceNotEligible
        case appleIntelligenceNotEnabled
        case modelNotReady
        case unavailable
    }

    public static var availability: Availability {
        #if canImport(FoundationModels)
        switch SystemLanguageModel.default.availability {
        case .available: .available
        case .unavailable(.deviceNotEligible): .deviceNotEligible
        case .unavailable(.appleIntelligenceNotEnabled): .appleIntelligenceNotEnabled
        case .unavailable(.modelNotReady): .modelNotReady
        case .unavailable: .unavailable
        }
        #else
        .unavailable
        #endif
    }

    /// Nil when the model can be used, otherwise why it cannot (in English;
    /// the app shows its own localized text for `availability`).
    public static var unavailableReason: String? {
        switch availability {
        case .available: nil
        case .deviceNotEligible: "This device does not support Apple Intelligence."
        case .appleIntelligenceNotEnabled: "Turn on Apple Intelligence in Settings to use the on-device model."
        case .modelNotReady: "The on-device model is still downloading. Try again later."
        case .unavailable: "The on-device model is not available."
        }
    }

    public func models() async throws -> [String] {
        [Self.modelID]
    }

    public func stream(_ request: ChatRequest) -> AsyncThrowingStream<StreamEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    #if canImport(FoundationModels)
                    if let reason = Self.unavailableReason { throw ProviderError.unavailable(reason) }
                    let (transcript, prompt) = Self.transcript(for: request)
                    let session = LanguageModelSession(model: .default, transcript: transcript)
                    let options = GenerationOptions(
                        temperature: request.parameters.temperature,
                        maximumResponseTokens: request.parameters.maxOutputTokens
                    )
                    // Snapshots carry the whole reply so far; yield what is new.
                    var sent = ""
                    for try await snapshot in session.streamResponse(to: prompt, options: options) {
                        let text = snapshot.content
                        if text.hasPrefix(sent) {
                            let piece = String(text.dropFirst(sent.count))
                            if !piece.isEmpty { continuation.yield(.text(piece)) }
                        } else {
                            // The model revised earlier text; append only the new tail.
                            continuation.yield(.text(String(text.dropFirst(min(sent.count, text.count)))))
                        }
                        sent = text
                    }
                    continuation.finish()
                    #else
                    throw ProviderError.unavailable("The on-device model is not available.")
                    #endif
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The text of the turns sent as history, trimmed to the character
    /// budget, and the prompt to answer. Tool results become plain text.
    static func trimmedHistory(for request: ChatRequest) -> (history: [ChatMessage], prompt: String) {
        var conversation = request.conversation
        var prompt = ""
        if let last = conversation.last, last.role == .user {
            prompt = last.content
            conversation.removeLast()
        }
        var budget = historyCharacterBudget - prompt.count - request.systemPrompt.count
        var kept: [ChatMessage] = []
        for message in conversation.reversed() {
            budget -= message.content.count
            if budget < 0 { break }
            kept.insert(message, at: 0)
        }
        return (kept, prompt)
    }

    #if canImport(FoundationModels)
    private static func transcript(for request: ChatRequest) -> (Transcript, String) {
        let (history, prompt) = trimmedHistory(for: request)
        func segments(_ text: String) -> [Transcript.Segment] {
            [.text(Transcript.TextSegment(content: text))]
        }

        var entries: [Transcript.Entry] = []
        let system = request.systemPrompt
        if !system.isEmpty {
            entries.append(.instructions(Transcript.Instructions(segments: segments(system), toolDefinitions: [])))
        }
        for message in history where !message.content.isEmpty {
            switch message.role {
            case .user, .tool, .system:
                entries.append(.prompt(Transcript.Prompt(segments: segments(message.content))))
            case .assistant:
                entries.append(.response(Transcript.Response(assetIDs: [], segments: segments(message.content))))
            }
        }
        return (Transcript(entries: entries), prompt)
    }
    #endif
}
