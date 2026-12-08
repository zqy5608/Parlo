import BackgroundTasks
import OSLog
import SwiftUI
import UIKit

/// Keeps replies streaming after the person leaves the app. A continued
/// processing task can run for minutes and shows its progress in a Live
/// Activity; a plain background task covers the seconds before it starts and
/// the times the system refuses it.
final class BackgroundReplies {
    static let shared = BackgroundReplies()
    /// Must match `BGTaskSchedulerPermittedIdentifiers` in Info.plist (`com.bo0lean.parlo.replies.*`).
    static let identifierPrefix = "com.bo0lean.parlo.replies."

    private let logger = Logger(subsystem: "com.bo0lean.parlo", category: "BackgroundReplies")
    private var task: BGContinuedProcessingTask?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var monitor: Task<Void, Never>?
    /// Whether a continued processing request is pending or running.
    private var hasRequest = false
    /// Whether the app is away and replies still need time.
    private var isNeeded = false
    /// Conversations followed since the app left, and the text count then.
    private var followed: Set<UUID> = []
    private var startCharacters = 0

    func sceneDidChange(to phase: ScenePhase, engine: ChatEngine) {
        switch phase {
        case .active: finish()
        case .inactive, .background: start(engine)
        @unknown default: break
        }
    }

    private func start(_ engine: ChatEngine) {
        guard !engine.busyConversationIDs.isEmpty, !isNeeded else { return }
        isNeeded = true
        followed = engine.busyConversationIDs
        startCharacters = engine.streamedCharacters
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "Replies") { [weak self] in
            self?.endBackgroundTask()
        }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if engine.busyConversationIDs.isEmpty {
                    self.finish()
                    return
                }
                self.updateProgress(engine)
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        submitRequest(engine)
    }

    private func submitRequest(_ engine: ChatEngine) {
        guard !hasRequest else { return }
        let identifier = Self.identifierPrefix + UUID().uuidString
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask else { return }
                self?.run(task, engine: engine)
            }
        }
        guard registered else {
            logger.error("Couldn’t register \(identifier, privacy: .public)")
            return
        }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: Self.title, subtitle: Self.subtitle(engine.busyConversationIDs.count))
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            hasRequest = true
        } catch {
            logger.error("Continued processing refused: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func run(_ task: BGContinuedProcessingTask, engine: ChatEngine) {
        guard isNeeded else {
            // The person came back before the task started.
            task.setTaskCompleted(success: true)
            hasRequest = false
            return
        }
        self.task = task
        task.expirationHandler = { [weak self] in
            Task { @MainActor in self?.completeTask(success: false) }
        }
        updateProgress(engine)
    }

    private func updateProgress(_ engine: ChatEngine) {
        followed.formUnion(engine.busyConversationIDs)
        guard let task else { return }
        let busy = engine.busyConversationIDs.count
        let finished = followed.count - busy
        // Each reply counts 1,000 units; streamed text fills a busy reply's
        // share up to 900 so the bar keeps moving while text arrives.
        let streamed = engine.streamedCharacters - startCharacters
        let perReply = busy > 0 ? min(900, streamed / busy) : 0
        task.progress.totalUnitCount = Int64(followed.count * 1000)
        task.progress.completedUnitCount = Int64(finished * 1000 + busy * perReply)
        task.updateTitle(Self.title, subtitle: Self.subtitle(busy))
    }

    private func finish() {
        isNeeded = false
        monitor?.cancel()
        monitor = nil
        completeTask(success: true)
        endBackgroundTask()
    }

    private func completeTask(success: Bool) {
        task?.setTaskCompleted(success: success)
        task = nil
        hasRequest = false
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    private static var title: String { String(localized: "Finishing Replies") }

    private static func subtitle(_ count: Int) -> String {
        String(localized: "\(count) replies in progress", comment: "Subtitle of the background progress shown while replies finish")
    }
}
