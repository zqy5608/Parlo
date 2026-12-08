import BackgroundTasks
import OSLog
import SwiftUI
import UIKit

/// Keeps replies streaming after the person leaves the app. A continued
/// processing task can run for minutes and shows its progress in a Live
/// Activity; a plain background task covers the times the system refuses it.
///
/// The system only accepts a continued processing request from the app in the
/// foreground, so the request goes in when a reply starts, while the person is
/// still here, not when they leave.
final class BackgroundReplies {
    static let shared = BackgroundReplies()
    /// Must match `BGTaskSchedulerPermittedIdentifiers` in Info.plist (`com.bo0lean.parlo.replies.*`).
    static let identifierPrefix = "com.bo0lean.parlo.replies."

    private enum Request {
        case none
        /// Submitted; the system hasn't started it yet.
        case pending(since: Date)
        case running(BGContinuedProcessingTask)
    }

    private let logger = Logger(subsystem: "com.bo0lean.parlo", category: "BackgroundReplies")
    private var request = Request.none
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var monitor: Task<Void, Never>?
    /// Conversations followed since the task started, the text count and
    /// time then, and the reply count last shown.
    private var followed: Set<UUID> = []
    private var startCharacters = 0
    private var startDate = Date.now
    private var shownCount = 0
    private var progressUpdates = 0

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [logger] _ in
            logger.info("App will terminate")
        }
    }

    /// Call after a reply starts.
    func replyDidStart(in engine: ChatEngine) {
        watch(engine)
        submitRequestIfNeeded(engine)
    }

    func sceneDidChange(to phase: ScenePhase, engine: ChatEngine) {
        logger.info("Scene \(String(describing: phase), privacy: .public), \(engine.busyConversationIDs.count) busy, task \(self.requestState, privacy: .public)")
        switch phase {
        case .active:
            endBackgroundTask()
        case .inactive, .background:
            guard !engine.busyConversationIDs.isEmpty else { return }
            if backgroundTaskID == .invalid {
                backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "Replies") { [weak self] in
                    self?.logger.info("Background time ran out")
                    self?.endBackgroundTask()
                }
            }
            watch(engine)
            // In case the reply started while the app was away, as when a
            // shortcut asks Parlo something.
            submitRequestIfNeeded(engine)
        @unknown default:
            break
        }
    }

    private func submitRequestIfNeeded(_ engine: ChatEngine) {
        switch request {
        case .running: return
        // The system starts a request at once or refuses it, so one that's
        // still pending after a while was lost.
        case .pending(let since) where since.timeIntervalSinceNow > -10: return
        case .none, .pending: break
        }
        guard UIApplication.shared.applicationState != .background else { return }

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
        let subtitle = Self.subtitle(engine.busyConversationIDs.count)
        request = .pending(since: .now)
        Task {
            do {
                try await Self.submit(identifier: identifier, title: Self.title, subtitle: subtitle)
                logger.info("Submitted \(identifier, privacy: .public)")
            } catch {
                logger.error("Continued processing refused: \(error.localizedDescription, privacy: .public)")
                if case .pending = request { request = .none }
            }
        }
    }

    /// Submits off the main thread, as the scheduler asks.
    @concurrent
    private static func submit(identifier: String, title: String, subtitle: String) async throws {
        let taskRequest = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
        // Start now or not at all: a request that waits could start after the
        // replies are done.
        taskRequest.strategy = .fail
        if #available(iOS 27.0, *) {
            // Reports every error, including the ones the older call misses.
            try await BGTaskScheduler.shared.submitTaskRequest(taskRequest)
        } else {
            try BGTaskScheduler.shared.submit(taskRequest)
        }
    }

    private func run(_ task: BGContinuedProcessingTask, engine: ChatEngine) {
        if case .running = request {
            task.setTaskCompleted(success: true)
            return
        }
        guard !engine.busyConversationIDs.isEmpty else {
            // The replies finished before the task started.
            task.setTaskCompleted(success: true)
            request = .none
            return
        }
        logger.info("Running \(task.identifier, privacy: .public)")
        request = .running(task)
        followed = engine.busyConversationIDs
        startCharacters = engine.streamedCharacters
        startDate = .now
        shownCount = followed.count
        task.expirationHandler = { [weak self] in
            self?.logger.info("Expiring \(task.identifier, privacy: .public)")
            Task { @MainActor in self?.expire(task) }
        }
        updateProgress(engine)
        watch(engine)
    }

    /// Follows the replies until they all finish.
    private func watch(_ engine: ChatEngine) {
        guard monitor == nil else { return }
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
    }

    private func updateProgress(_ engine: ChatEngine) {
        guard case .running(let task) = request else { return }
        followed.formUnion(engine.busyConversationIDs)
        let busy = engine.busyConversationIDs.count
        let finished = followed.count - busy
        // A reply's length is unknown, so streamed text and elapsed time move
        // each busy reply toward 90 % of its share without reaching it. The
        // bar keeps moving through slow stretches, such as a model thinking
        // without streaming, because the system expires tasks that look stuck.
        let perReply: Int64 = 1_000_000
        let streamed = Double(engine.streamedCharacters - startCharacters) / Double(max(busy, 1))
        let work = streamed + 20 * Date.now.timeIntervalSince(startDate)
        let share = 0.9 * work / (work + 3000)
        let total = Int64(followed.count) * perReply
        let completed = Int64(finished) * perReply + Int64(Double(busy) * share * Double(perReply))
        task.progress.totalUnitCount = total
        task.progress.completedUnitCount = min(total - 1, max(task.progress.completedUnitCount, completed))
        progressUpdates += 1
        if progressUpdates % 10 == 1 {
            logger.debug("Progress \(task.progress.completedUnitCount) of \(total), \(busy) busy")
        }
        if busy != shownCount {
            shownCount = busy
            task.updateTitle(Self.title, subtitle: Self.subtitle(busy))
        }
    }

    private func finish() {
        monitor?.cancel()
        monitor = nil
        logger.info("Replies finished, task \(self.requestState, privacy: .public)")
        if case .running(let task) = request {
            task.progress.completedUnitCount = task.progress.totalUnitCount
            task.setTaskCompleted(success: true)
            request = .none
        }
        followed = []
        endBackgroundTask()
    }

    private func expire(_ task: BGContinuedProcessingTask) {
        guard case .running(let current) = request, current === task else { return }
        logger.info("Expired \(task.identifier, privacy: .public)")
        task.setTaskCompleted(success: false)
        request = .none
    }

    private var requestState: String {
        switch request {
        case .none: "none"
        case .pending: "pending"
        case .running: "running"
        }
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
