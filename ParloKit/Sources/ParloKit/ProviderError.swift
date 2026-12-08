import Foundation

public enum ProviderError: Error, Sendable, Equatable {
    /// The server answered with a non-success status.
    case http(status: Int, message: String?)
    /// The server reported an error inside an otherwise successful response.
    case api(message: String)
    /// The response could not be understood.
    case invalidResponse
    /// The provider cannot be used on this device, such as the on-device
    /// model when Apple Intelligence is off.
    case unavailable(String)
}

extension ProviderError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .http(status, message):
            let detail = message.flatMap { $0.isEmpty ? nil : $0 }
                ?? HTTPURLResponse.localizedString(forStatusCode: status)
            return "HTTP \(status): \(detail)"
        case let .api(message):
            return message
        case .invalidResponse:
            return "The server sent a response that could not be read."
        case let .unavailable(reason):
            return reason
        }
    }
}

extension ProviderError {
    /// Whether another API key of the same provider might succeed: the key
    /// was rejected, or it hit its rate limit or quota.
    public var suggestsTryingAnotherKey: Bool {
        guard case let .http(status, _) = self else { return false }
        return [401, 402, 403, 429].contains(status)
    }

    /// The human-readable message in an error response body, in any of the
    /// shapes providers use: `{"error": {"message": …}}`, `{"error": "…"}`,
    /// `{"message": …}`, `{"detail": …}`, a Gemini or Anthropic error object,
    /// or failing that the start of the body as text.
    public static func message(in body: Data) -> String? {
        if let json = try? JSONValue.payload(body) {
            // Gemini wraps errors in a one-element array on some endpoints.
            let object = json.arrayValue?.first ?? json
            if let message = object["error"]?["message"]?.stringValue { return message }
            for key in ["error", "message", "detail"] {
                if let message = object[key]?.stringValue { return message }
            }
        }
        let text = String(decoding: body.prefix(300), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
