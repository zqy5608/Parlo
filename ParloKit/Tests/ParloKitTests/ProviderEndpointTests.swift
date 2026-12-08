import Testing
@testable import ParloKit

struct ProviderEndpointTests {
    @Test(arguments: [
        ("https://api.openai.com/v1", "https://api.openai.com/v1"),
        ("  https://api.openai.com/v1/  ", "https://api.openai.com/v1"),
        ("https://api.deepseek.com/v1/chat/completions", "https://api.deepseek.com/v1"),
        ("https://openrouter.ai/api/v1/models/", "https://openrouter.ai/api/v1"),
        ("http://localhost:11434/v1", "http://localhost:11434/v1"),
    ])
    func normalizesBaseURL(input: String, expected: String) {
        #expect(ProviderEndpoint.baseURL(from: input)?.absoluteString == expected)
    }

    @Test(arguments: ["", "api.openai.com/v1", "ftp://example.com", "https://"])
    func rejectsInvalidBaseURL(input: String) {
        #expect(ProviderEndpoint.baseURL(from: input) == nil)
    }
}
