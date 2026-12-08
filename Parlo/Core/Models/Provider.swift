import Foundation
import ParloKit
import SwiftData

/// An OpenAI-compatible service. Its API key lives in the Keychain under `id`.
@Model
final class Provider {
    @Attribute(.unique) var id: UUID
    var name: String
    /// The base URL as entered, normalized when used.
    var baseURL: String
    /// Models the person chose to show in the model menu.
    var modelIDs: [String]
    var createdAt: Date

    init(id: UUID = UUID(), name: String, baseURL: String, modelIDs: [String] = [], createdAt: Date = .now) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.modelIDs = modelIDs
        self.createdAt = createdAt
    }

    var keychainAccount: String { id.uuidString }

    func endpoint() throws -> ProviderEndpoint? {
        guard let url = ProviderEndpoint.baseURL(from: baseURL) else { return nil }
        return ProviderEndpoint(baseURL: url, apiKey: try KeychainStore.value(for: keychainAccount) ?? "")
    }
}
