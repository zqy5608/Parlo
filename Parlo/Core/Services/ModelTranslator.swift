import Foundation
import ParloKit
import SwiftData

/// Translates replies with the model chosen under Translation, for languages
/// or text the system translator doesn't handle well.
enum ModelTranslator {
    static func translate(_ text: String, to language: Locale.Language, context: ModelContext) async throws -> String {
        let (endpoint, model, kind) = try MediaService.translation.endpoint(in: context)
        let request = ChatRequest(
            model: model,
            messages: [
                ChatMessage(role: .system, content: instructions(for: language)),
                ChatMessage(role: .user, content: text),
            ],
            parameters: GenerationParameters(temperature: 0.2)
        )
        let translation = try await ModelClients.make(kind: kind, endpoint: endpoint).complete(request)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !translation.isEmpty else {
            throw ProviderError.api(message: String(localized: "The model returned an empty response."))
        }
        return translation
    }

    static func instructions(for language: Locale.Language) -> String {
        let name = Locale(identifier: "en").localizedString(forIdentifier: language.maximalIdentifier) ?? language.maximalIdentifier
        return """
        You are a translator. Translate the user's message into \(name). Keep Markdown formatting, code, \
        formulas, links and names unchanged. Reply with the translation only, without notes.
        """
    }

    /// Languages offered as translation targets, named in the person's language.
    static let targetLanguages: [String] = [
        "zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de", "es", "pt", "it", "ru", "ar", "th", "vi", "id", "tr", "nl", "pl", "uk", "hi",
    ]
}
