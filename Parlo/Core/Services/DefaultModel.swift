import Foundation
import SwiftData

/// The model new chats start with, kept in user defaults.
enum DefaultModel {
    static let providerIDKey = "defaultProviderID"
    static let modelIDKey = "defaultModelID"

    static func selection(providerID: String, modelID: String) -> ModelSelection? {
        guard let id = UUID(uuidString: providerID), !modelID.isEmpty else { return nil }
        return ModelSelection(providerID: id, modelID: modelID)
    }
}

extension ModelChoice {
    /// The model a new chat with `assistant` starts with: the assistant's own
    /// model, then the app default, then the first model available.
    static func forNewChat(with assistant: Assistant, in context: ModelContext) -> ModelChoice? {
        let providers = (try? context.fetch(FetchDescriptor<Provider>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        let defaults = UserDefaults.standard
        let appDefault = DefaultModel.selection(
            providerID: defaults.string(forKey: DefaultModel.providerIDKey) ?? "",
            modelID: defaults.string(forKey: DefaultModel.modelIDKey) ?? ""
        )
        guard let selection = ModelSelection.resolve(
            preferred: [assistant.defaultModel, appDefault],
            available: providers.map { (providerID: $0.id, modelIDs: $0.modelIDs) }
        ), let provider = providers.first(where: { $0.id == selection.providerID }) else { return nil }
        return ModelChoice(provider: provider, model: selection.modelID)
    }
}
