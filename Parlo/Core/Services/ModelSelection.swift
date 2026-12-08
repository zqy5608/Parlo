import Foundation

/// A model on a specific provider.
nonisolated struct ModelSelection: Hashable, Sendable {
    var providerID: UUID
    var modelID: String
}

extension ModelSelection {
    /// Returns the first preferred selection that is still available, or else
    /// the first model of the first provider that has one.
    nonisolated static func resolve(
        preferred: [ModelSelection?],
        available: [(providerID: UUID, modelIDs: [String])]
    ) -> ModelSelection? {
        for case let selection? in preferred
        where available.contains(where: { $0.providerID == selection.providerID && $0.modelIDs.contains(selection.modelID) }) {
            return selection
        }
        guard let provider = available.first(where: { !$0.modelIDs.isEmpty }) else { return nil }
        return ModelSelection(providerID: provider.providerID, modelID: provider.modelIDs[0])
    }
}
