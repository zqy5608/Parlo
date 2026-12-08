import Foundation

public enum ProviderError: Error, Sendable, Equatable {
    /// The server answered with a non-success status.
    case http(status: Int, message: String?)
    /// The server reported an error inside an otherwise successful response.
    case api(message: String)
    /// The response could not be understood.
    case invalidResponse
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
        }
    }
}
