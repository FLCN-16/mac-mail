import MailStorage
import SwiftUI

/// Drives the queued→sending→sent/failed outbox pipeline (CMP-09, CMP-10).
///
/// Polls SQLite on launch and on a timer using `OutboxPipeline`'s pure
/// transition plan, executes sends through `LinkedAccounts`, and keeps the
/// draft alive across attempts: it is only discarded after the server
/// accepts the message, and a failed send exposes retry/cancel.
@MainActor
@Observable
final class OutboxDispatcher {
    private(set) var jobs: [OutboxJobRecord] = []

    /// Outbox problem surfaced by the send path, for the outbox UI.
    var linkedOutboxIssue: String? { linked.outboxIssue }

    /// Seconds between dispatch passes; the timer loop re-reads this.
    var pollInterval: TimeInterval = 15
    /// Injectable clock for tests and previews.
    var now: @Sendable () -> Date = { Date() }

    private var loop: Task<Void, Never>?
    private var isDispatching = false
    private let linked: LinkedAccounts
    private let composeStore: ComposeStore
    /// Set by the app entry; posts failed-send notifications (SYS-02).
    weak var notificationCoordinator: NotificationCoordinator?

    init(linked: LinkedAccounts, composeStore: ComposeStore) {
        self.linked = linked
        self.composeStore = composeStore
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            await self?.runPass()
            while !Task.isCancelled {
                guard let self else { return }
                let interval = self.pollInterval
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { return }
                await self.runPass()
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    /// Reloads visible job state and executes due transitions.
    func runPass() async {
        guard !isDispatching, let db = linked.localStore.database else { return }
        isDispatching = true
        defer { isDispatching = false }
        do {
            let current = try await db.fetchOutboxJobs()
            for transition in OutboxPipeline.plan(for: current, now: now()) {
                await apply(transition)
            }
            jobs = try await db.fetchOutboxJobs()
        } catch {
            linked.recordOutboxIssue(error.localizedDescription)
        }
    }

    private func apply(_ transition: OutboxPipeline.Transition) async {
        guard let db = linked.localStore.database else { return }
        switch transition {
        case .promoteToQueued(let id):
            guard var job = try? await db.fetchOutboxJob(id: id) else { return }
            job.status = .queued
            job.updatedAt = now()
            try? await db.upsertOutboxJob(job)
        case .beginSending(let id):
            guard var job = try? await db.fetchOutboxJob(id: id) else { return }
            guard job.status == .queued else { return }
            job.status = .sending
            job.updatedAt = now()
            try? await db.upsertOutboxJob(job)
            await deliver(job)
        case .completeSent, .failSending:
            break // produced by deliver, not planned
        }
    }

    /// Sends one claimed job, then records the outcome. The draft is kept on
    /// failure so the outbox UI can offer retry (CMP-10).
    private func deliver(_ claimed: OutboxJobRecord) async {
        var job = claimed
        guard let db = linked.localStore.database else { return }
        do {
            let draft = try decodeDraft(job)
            try await linked.send(draft, store: composeStore)
            job.status = .sent
            job.updatedAt = now()
            job.lastError = nil
            try await db.upsertOutboxJob(job)
            try await db.recordSentDraft(SentDraftRecord(
                draftID: job.draftID,
                accountID: job.accountID,
                outboxJobID: job.id,
                sentAt: now()
            ))
            // The server accepted the message; the draft copy can go.
            try? composeStore.discard(UUID(uuidString: job.draftID) ?? UUID())
        } catch {
            guard var failed = try? await db.fetchOutboxJob(id: job.id) else { return }
            failed.status = .failed
            failed.attemptCount += 1
            failed.lastError = error.localizedDescription
            failed.updatedAt = now()
            try? await db.upsertOutboxJob(failed)
            linked.recordOutboxIssue("Outbox send failed: \(error.localizedDescription)")
            // SYS-02: a failed scheduled send must be visible even when the
            // app window is closed.
            let subject = (try? decodeDraft(failed))?.subject ?? "Message"
            notificationCoordinator?.postSendFailure(subject: subject)
        }
    }

    private func decodeDraft(_ job: OutboxJobRecord) throws -> MailDraft {
        guard let data = job.payloadSnapshotJSON.data(using: .utf8) else {
            throw LinkMailError.message("The queued message is unreadable.")
        }
        return try JSONDecoder().decode(MailDraft.self, from: data)
    }

    // MARK: - User actions from the outbox UI

    /// Cancels an undo-window or queued job and returns the draft to Drafts.
    func cancel(jobID: String) async {
        guard let db = linked.localStore.database,
              let job = try? await db.fetchOutboxJob(id: jobID) else { return }
        try? await db.dequeueOutboxJob(id: jobID)
        if let uuid = UUID(uuidString: job.draftID),
           var draft = composeStore.messages.first(where: { $0.id == uuid }) {
            draft.queuedFor = nil
            try? composeStore.save(draft)
        }
        jobs = (try? await db.fetchOutboxJobs()) ?? jobs
    }

    /// Re-queues a failed job for the next dispatch pass.
    func retry(jobID: String) async {
        guard let db = linked.localStore.database,
              var job = try? await db.fetchOutboxJob(id: jobID), job.status == .failed else { return }
        job.status = .queued
        job.lastError = nil
        job.updatedAt = now()
        try? await db.upsertOutboxJob(job)
        jobs = (try? await db.fetchOutboxJobs()) ?? jobs
        await runPass()
    }
}
