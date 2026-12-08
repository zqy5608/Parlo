import Foundation
import ParloKit
import SwiftData

/// Features that call a provider apart from chat. Each remembers its own
/// provider and model, chosen in Settings.
enum MediaService: String, CaseIterable {
    case imageGeneration
    case speech
    case transcription
    case translation

    var providerKey: String { "\(rawValue).providerID" }
    var modelKey: String { "\(rawValue).model" }

    var defaultModel: String {
        switch self {
        case .imageGeneration: "gpt-image-1"
        case .speech: "gpt-4o-mini-tts"
        case .transcription: "gpt-4o-mini-transcribe"
        case .translation: ""
        }
    }

    /// Image, speech and transcription endpoints are OpenAI-style; any
    /// remote provider can translate.
    func accepts(_ kind: ProviderKind) -> Bool {
        switch self {
        case .imageGeneration, .speech, .transcription: kind == .openAIChat || kind == .openAIResponses
        case .translation: kind.isRemote
        }
    }

    var providerID: UUID? {
        UserDefaults.standard.string(forKey: providerKey).flatMap(UUID.init(uuidString:))
    }

    var model: String {
        let stored = UserDefaults.standard.string(forKey: modelKey)?.trimmingCharacters(in: .whitespaces) ?? ""
        return stored.isEmpty ? defaultModel : stored
    }

    func provider(in context: ModelContext) -> Provider? {
        guard let id = providerID else { return nil }
        return try? context.fetch(FetchDescriptor<Provider>(predicate: #Predicate { $0.id == id })).first
    }

    /// The provider's endpoint with its first key, and the model to use.
    func endpoint(in context: ModelContext) throws -> (endpoint: ProviderEndpoint, model: String, kind: ProviderKind) {
        guard let provider = provider(in: context) else {
            throw ProviderError.unavailable(String(localized: "Choose a provider for this feature in Settings first."))
        }
        guard let endpoint = provider.endpoint(apiKey: try provider.apiKeys().first ?? "") else {
            throw ProviderError.unavailable(String(localized: "The provider's base URL is not valid. Check it in Settings."))
        }
        let model = self.model
        guard !model.isEmpty else {
            throw ProviderError.unavailable(String(localized: "Choose a model for this feature in Settings first."))
        }
        return (endpoint, model, provider.kind)
    }
}

/// Settings of the media features that aren't a provider and model.
enum MediaSettings {
    static let imageSizeKey = "imageGeneration.size"

    /// `SpeechEngine` raw value.
    static let speechEngineKey = "speech.engine"
    static let systemVoiceKey = "speech.systemVoice"
    static let speechRateKey = "speech.rate"
    static let cloudVoiceKey = "speech.cloudVoice"

    /// `TranscriptionEngine` raw value.
    static let transcriptionEngineKey = "transcription.engine"

    /// `TranslationEngine` raw value.
    static let translationEngineKey = "translation.engine"
    /// BCP 47 code of the language replies are translated into.
    static let translationTargetKey = "translation.target"

    static var imageSize: String { UserDefaults.standard.string(forKey: imageSizeKey) ?? "" }

    static var speechEngine: SpeechEngine {
        UserDefaults.standard.string(forKey: speechEngineKey).flatMap(SpeechEngine.init) ?? .system
    }

    static var transcriptionEngine: TranscriptionEngine {
        UserDefaults.standard.string(forKey: transcriptionEngineKey).flatMap(TranscriptionEngine.init) ?? .onDevice
    }

    static var translationEngine: TranslationEngine {
        UserDefaults.standard.string(forKey: translationEngineKey).flatMap(TranslationEngine.init) ?? .system
    }

    static var translationTarget: Locale.Language {
        if let code = UserDefaults.standard.string(forKey: translationTargetKey), !code.isEmpty {
            return Locale.Language(identifier: code)
        }
        return Locale.Language(identifier: Locale.preferredLanguages.first ?? "en")
    }
}

enum SpeechEngine: String, CaseIterable {
    case system
    case cloud
}

enum TranscriptionEngine: String, CaseIterable {
    case onDevice
    case cloud
}

enum TranslationEngine: String, CaseIterable {
    case system
    case model
}
