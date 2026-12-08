import Foundation
import Testing
@testable import Parlo

struct ModelSelectionTests {
    private let openAI = UUID()
    private let local = UUID()

    private var available: [(providerID: UUID, modelIDs: [String])] {
        [(openAI, ["gpt-a", "gpt-b"]), (local, ["llama"])]
    }

    @Test func prefersTheConversationsOwnModel() {
        let own = ModelSelection(providerID: local, modelID: "llama")
        let fallback = ModelSelection(providerID: openAI, modelID: "gpt-b")
        #expect(ModelSelection.resolve(preferred: [own, fallback], available: available) == own)
    }

    @Test func skipsAModelThatWasRemoved() {
        let removed = ModelSelection(providerID: openAI, modelID: "gpt-old")
        let fallback = ModelSelection(providerID: openAI, modelID: "gpt-b")
        #expect(ModelSelection.resolve(preferred: [removed, fallback], available: available) == fallback)
    }

    @Test func fallsBackToTheFirstAvailableModel() {
        let expected = ModelSelection(providerID: openAI, modelID: "gpt-a")
        #expect(ModelSelection.resolve(preferred: [nil, nil], available: available) == expected)
    }

    @Test func skipsProvidersWithoutModels() {
        let expected = ModelSelection(providerID: local, modelID: "llama")
        #expect(ModelSelection.resolve(preferred: [], available: [(openAI, []), (local, ["llama"])]) == expected)
    }

    @Test func returnsNilWhenNothingIsAvailable() {
        #expect(ModelSelection.resolve(preferred: [nil], available: []) == nil)
    }
}
