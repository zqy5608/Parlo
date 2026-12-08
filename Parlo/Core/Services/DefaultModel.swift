import Foundation

/// The model new chats start with, kept in user defaults.
enum DefaultModel {
    static let providerIDKey = "defaultProviderID"
    static let modelIDKey = "defaultModelID"

    static func selection(providerID: String, modelID: String) -> ModelSelection? {
        guard let id = UUID(uuidString: providerID), !modelID.isEmpty else { return nil }
        return ModelSelection(providerID: id, modelID: modelID)
    }
}
