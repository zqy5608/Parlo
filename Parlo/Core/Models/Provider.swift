import Foundation
import ParloKit
import SwiftData

/// A model provider: a remote API in one of the supported dialects, or the
/// on-device model. Its API keys live in the Keychain under `id`.
@Model
final class Provider {
    @Attribute(.unique) var id: UUID
    var name: String
    /// The base URL as entered, normalized when used. Empty for the on-device model.
    var baseURL: String
    /// Models the person chose to show in the model menu.
    var modelIDs: [String]
    var createdAt: Date
    /// `ProviderKind` raw value; stored as text so new kinds need no migration.
    var kindRaw: String = ProviderKind.openAIChat.rawValue
    /// Custom headers as JSON, an array of `HeaderField`.
    var headersJSON: String = ""
    /// A JSON object merged into every chat request body.
    var extraBodyJSON: String = ""
    /// Whether replies use OpenAI Responses background mode: the server
    /// finishes them even when Parlo closes. Only the Responses API has it.
    var backgroundResponses = false

    init(
        id: UUID = UUID(),
        name: String,
        kind: ProviderKind = .openAIChat,
        baseURL: String,
        modelIDs: [String] = [],
        createdAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.kindRaw = kind.rawValue
        self.baseURL = baseURL
        self.modelIDs = modelIDs
        self.createdAt = createdAt
    }

    var kind: ProviderKind {
        get { ProviderKind(rawValue: kindRaw) ?? .openAIChat }
        set { kindRaw = newValue.rawValue }
    }

    var keychainAccount: String { id.uuidString }

    var usesBackgroundResponses: Bool { kind == .openAIResponses && backgroundResponses }

    var headerFields: [HeaderField] {
        get { HeaderField.decodeList(headersJSON) }
        set { headersJSON = HeaderField.encodeList(newValue) }
    }

    /// The extra body as an object; empty when unset or not a JSON object.
    var extraBody: [String: JSONValue] {
        let text = extraBodyJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let value = try? JSONValue(parsing: text) else { return [:] }
        return value.objectValue ?? [:]
    }

    /// All API keys, in order. Empty for keyless servers.
    func apiKeys() throws -> [String] {
        APIKeyList.decode(try KeychainStore.value(for: keychainAccount))
    }

    func setAPIKeys(_ keys: [String]) throws {
        try KeychainStore.setValue(APIKeyList.encode(keys), for: keychainAccount)
    }

    /// The endpoint for one of the keys, or nil when the base URL is invalid.
    func endpoint(apiKey: String) -> ProviderEndpoint? {
        if kind == .appleOnDevice {
            // The on-device client ignores the endpoint; any valid URL will do.
            return ProviderEndpoint(baseURL: URL(string: "about:blank")!, apiKey: "")
        }
        guard let url = ProviderEndpoint.baseURL(from: baseURL) else { return nil }
        let headers = Dictionary(
            headerFields.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }.map { ($0.name, $0.value) },
            uniquingKeysWith: { _, last in last }
        )
        return ProviderEndpoint(baseURL: url, apiKey: apiKey, headers: headers, extraBody: extraBody)
    }
}

/// One custom HTTP header of a provider.
nonisolated struct HeaderField: Codable, Hashable, Sendable, Identifiable {
    var id = UUID()
    var name: String
    var value: String

    static func decodeList(_ json: String) -> [HeaderField] {
        guard !json.isEmpty, let list = try? JSONDecoder().decode([HeaderField].self, from: Data(json.utf8)) else { return [] }
        return list
    }

    static func encodeList(_ list: [HeaderField]) -> String {
        guard !list.isEmpty, let data = try? JSONEncoder().encode(list) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// How several API keys are stored in one Keychain item: a JSON array. A
/// plain string (how one key was stored before) still reads as one key.
nonisolated enum APIKeyList {
    static func decode(_ stored: String?) -> [String] {
        guard let stored, !stored.isEmpty else { return [] }
        if stored.hasPrefix("["), let keys = try? JSONDecoder().decode([String].self, from: Data(stored.utf8)) {
            return keys
        }
        return [stored]
    }

    /// Trims keys and drops empty ones; an empty list encodes as "".
    static func encode(_ keys: [String]) -> String {
        let cleaned = keys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty, let data = try? JSONEncoder().encode(cleaned) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}
