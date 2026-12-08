import Foundation
import ParloKit

/// A known provider offered when adding one, so people only need a key.
nonisolated struct ProviderPreset: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let kind: ProviderKind
    let baseURL: String
    /// Where people get a key, shown as a link while editing.
    let keyPage: URL?
    /// True for servers on the person's own network that need no key.
    var isLocal = false

    init(_ id: String, _ name: String, _ kind: ProviderKind, _ baseURL: String, keyPage: String? = nil, isLocal: Bool = false) {
        self.id = id
        self.name = name
        self.kind = kind
        self.baseURL = baseURL
        self.keyPage = keyPage.flatMap(URL.init(string:))
        self.isLocal = isLocal
    }
}

extension ProviderPreset {
    static let onDevice = ProviderPreset("apple", "Apple Intelligence", .appleOnDevice, "")
    static let custom = ProviderPreset("custom", "", .openAIChat, "")

    /// Cloud providers, in the order shown.
    static let cloud: [ProviderPreset] = [
        ProviderPreset("openai", "OpenAI", .openAIResponses, "https://api.openai.com/v1", keyPage: "https://platform.openai.com/api-keys"),
        ProviderPreset("anthropic", "Anthropic", .anthropic, "https://api.anthropic.com/v1", keyPage: "https://console.anthropic.com/settings/keys"),
        ProviderPreset("gemini", "Google Gemini", .gemini, "https://generativelanguage.googleapis.com/v1beta", keyPage: "https://aistudio.google.com/apikey"),
        ProviderPreset("openrouter", "OpenRouter", .openAIChat, "https://openrouter.ai/api/v1", keyPage: "https://openrouter.ai/keys"),
        ProviderPreset("deepseek", "DeepSeek", .openAIChat, "https://api.deepseek.com/v1", keyPage: "https://platform.deepseek.com/api_keys"),
        ProviderPreset("xai", "xAI", .openAIChat, "https://api.x.ai/v1", keyPage: "https://console.x.ai"),
        ProviderPreset("mistral", "Mistral", .openAIChat, "https://api.mistral.ai/v1", keyPage: "https://console.mistral.ai/api-keys"),
        ProviderPreset("groq", "Groq", .openAIChat, "https://api.groq.com/openai/v1", keyPage: "https://console.groq.com/keys"),
        ProviderPreset("qwen", "Alibaba Cloud Qwen", .openAIChat, "https://dashscope.aliyuncs.com/compatible-mode/v1", keyPage: "https://bailian.console.aliyun.com"),
        ProviderPreset("moonshot", "Moonshot AI", .openAIChat, "https://api.moonshot.cn/v1", keyPage: "https://platform.moonshot.cn/console/api-keys"),
        ProviderPreset("zhipu", "Zhipu GLM", .openAIChat, "https://open.bigmodel.cn/api/paas/v4", keyPage: "https://open.bigmodel.cn/usercenter/apikeys"),
        ProviderPreset("volcengine", "Volcengine Ark", .openAIChat, "https://ark.cn-beijing.volces.com/api/v3", keyPage: "https://console.volcengine.com/ark"),
        ProviderPreset("siliconflow", "SiliconFlow", .openAIChat, "https://api.siliconflow.cn/v1", keyPage: "https://cloud.siliconflow.cn/account/ak"),
    ]

    /// Servers people run themselves.
    static let local: [ProviderPreset] = [
        ProviderPreset("ollama", "Ollama", .openAIChat, "http://localhost:11434/v1", isLocal: true),
        ProviderPreset("lmstudio", "LM Studio", .openAIChat, "http://localhost:1234/v1", isLocal: true),
    ]
}

extension ProviderKind {
    /// The API dialect as shown in settings.
    var displayName: String {
        switch self {
        case .openAIChat: String(localized: "OpenAI Chat Completions")
        case .openAIResponses: String(localized: "OpenAI Responses")
        case .anthropic: String(localized: "Anthropic Messages")
        case .gemini: String(localized: "Google Gemini")
        case .appleOnDevice: String(localized: "On-Device (Apple Intelligence)")
        }
    }

    /// Whether the dialect has a reasoning effort setting Parlo can send.
    var supportsReasoningEffort: Bool { self != .appleOnDevice }
}

extension OnDeviceModelClient {
    /// Why the on-device model cannot be used, for display; nil when it can.
    static var localizedUnavailableReason: String? {
        switch availability {
        case .available: nil
        case .deviceNotEligible: String(localized: "This device does not support Apple Intelligence.")
        case .appleIntelligenceNotEnabled: String(localized: "Turn on Apple Intelligence in Settings to use the on-device model.")
        case .modelNotReady: String(localized: "The on-device model is still downloading. Try again later.")
        case .unavailable: String(localized: "The on-device model is not available.")
        }
    }
}
