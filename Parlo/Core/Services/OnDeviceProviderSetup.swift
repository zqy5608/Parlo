import Foundation
import ParloKit
import SwiftData

/// Adds Apple Intelligence as a provider the first time the app finds it
/// available, so chatting works without any setup. Runs once: deleting the
/// provider later is respected.
enum OnDeviceProviderSetup {
    static let didRunKey = "didAddOnDeviceProvider"

    static func run(in context: ModelContext) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: didRunKey), OnDeviceModelClient.unavailableReason == nil else { return }
        defaults.set(true, forKey: didRunKey)

        let kind = ProviderKind.appleOnDevice.rawValue
        let existing = (try? context.fetchCount(FetchDescriptor<Provider>(predicate: #Predicate { $0.kindRaw == kind }))) ?? 0
        guard existing == 0 else { return }
        context.insert(Provider(
            name: "Apple Intelligence",
            kind: .appleOnDevice,
            baseURL: "",
            modelIDs: [OnDeviceModelClient.modelID]
        ))
    }
}
