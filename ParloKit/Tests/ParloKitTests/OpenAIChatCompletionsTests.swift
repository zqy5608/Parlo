import Foundation
import Testing
@testable import ParloKit

struct OpenAIChatCompletionsTests {
    private let endpoint = ProviderEndpoint(baseURL: URL(string: "https://api.example.com/v1")!, apiKey: "sk-test")

    @Test func buildsStreamingRequest() throws {
        let request = try OpenAIChatCompletions.chatRequest(
            endpoint: endpoint,
            model: "gpt-test",
            messages: [ChatMessage(role: .system, content: "Be brief."), ChatMessage(role: .user, content: "Hi")]
        )
        #expect(request.url?.absoluteString == "https://api.example.com/v1/chat/completions")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")

        let body = try #require(request.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] as? String == "gpt-test")
        #expect(json["stream"] as? Bool == true)
        let messages = try #require(json["messages"] as? [[String: String]])
        #expect(messages == [["role": "system", "content": "Be brief."], ["role": "user", "content": "Hi"]])
    }

    @Test func omitsAuthorizationWithoutKey() throws {
        let keyless = ProviderEndpoint(baseURL: endpoint.baseURL, apiKey: "  ")
        let request = try OpenAIChatCompletions.chatRequest(endpoint: keyless, model: "m", messages: [])
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func decodesTextDelta() throws {
        let chunk = try OpenAIChatCompletions.decodeChunk(
            #"{"choices":[{"index":0,"delta":{"role":"assistant","content":"Hel"},"finish_reason":null}]}"#
        )
        #expect(chunk == .events([.text("Hel")]))
    }

    @Test func decodesBothReasoningFieldNames() throws {
        let deepSeek = try OpenAIChatCompletions.decodeChunk(#"{"choices":[{"delta":{"reasoning_content":"think"}}]}"#)
        let openRouter = try OpenAIChatCompletions.decodeChunk(#"{"choices":[{"delta":{"reasoning":"think"}}]}"#)
        #expect(deepSeek == .events([.reasoning("think")]))
        #expect(openRouter == .events([.reasoning("think")]))
    }

    @Test func decodesUsage() throws {
        let chunk = try OpenAIChatCompletions.decodeChunk(
            #"{"choices":[],"usage":{"prompt_tokens":12,"completion_tokens":34,"prompt_tokens_details":{"cached_tokens":5}}}"#
        )
        #expect(chunk == .events([.usage(TokenUsage(inputTokens: 12, outputTokens: 34, cachedInputTokens: 5))]))
    }

    @Test func recognizesDone() throws {
        #expect(try OpenAIChatCompletions.decodeChunk(" [DONE]") == .done)
    }

    @Test func throwsErrorSentInsideStream() {
        #expect(throws: ProviderError.api(message: "Rate limited")) {
            try OpenAIChatCompletions.decodeChunk(#"{"error":{"message":"Rate limited","type":"rate_limit"}}"#)
        }
        #expect(throws: ProviderError.api(message: "Bad key")) {
            try OpenAIChatCompletions.decodeChunk(#"{"error":"Bad key"}"#)
        }
    }

    @Test func decodesNonStreamedCompletion() throws {
        let body = Data(#"{"choices":[{"message":{"role":"assistant","content":"Done.","reasoning_content":"Hmm"}}]}"#.utf8)
        #expect(try OpenAIChatCompletions.decodeCompletion(body) == [.reasoning("Hmm"), .text("Done.")])
    }

    @Test func decodesAndSortsModels() throws {
        let body = Data(#"{"object":"list","data":[{"id":"model-10"},{"id":"Model-2"},{"id":"alpha"}]}"#.utf8)
        #expect(try OpenAIChatCompletions.decodeModels(body) == ["alpha", "Model-2", "model-10"])
    }

    @Test func extractsServerErrorMessage() {
        let nested = OpenAIChatCompletions.error(status: 401, body: Data(#"{"error":{"message":"Invalid API key"}}"#.utf8))
        let flat = OpenAIChatCompletions.error(status: 400, body: Data(#"{"detail":"Unknown model"}"#.utf8))
        let plain = OpenAIChatCompletions.error(status: 502, body: Data("Bad Gateway".utf8))
        let empty = OpenAIChatCompletions.error(status: 500, body: Data())
        #expect(nested == .http(status: 401, message: "Invalid API key"))
        #expect(flat == .http(status: 400, message: "Unknown model"))
        #expect(plain == .http(status: 502, message: "Bad Gateway"))
        #expect(empty == .http(status: 500, message: nil))
    }
}
