import MailStorage
import SwiftUI

/// Launch/wake reconciler for snoozes and reminders (INB-08, SCH-03).
///
/// Runs `SnoozeReconciler`'s plan against the DB on launch, periodically,
/// and after each pass of the outbox dispatcher's clock. Fulfilled snoozes
/// close their row (the thread reappears — it survives relaunch because the
/// state lives in SQLite, not the in-session `snoozedUntil` map) and due
/// reminders are marked surfaced exactly once.
@MainActor
@Observable
final class SnoozeReminderReconciler {
    /// Threads that resurfaced since the last pass, for the UI to surface.
    private(set) var resurfacedThreadIDs: [String] = []
    /// Reminders that came due since the last pass.
    private(set) var dueReminders: [ReminderRecord] = []

    private var loop: Task<Void, Never>?
    private let linked: LinkedAccounts
    /// Injectable clock for tests and previews.
    var now: @Sendable () -> Date = { Date() }

    init(linked: LinkedAccounts) {
        self.linked = linked
    }

    func start(pollInterval: TimeInterval = 30) {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            await self?.runPass()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(pollInterval))
                guard !Task.isCancelled else { return }
                await self?.runPass()
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    /// One reconciliation pass: read active records, plan, apply outcomes.
    @discardableResult
    func runPass() async -> SnoozeReconciler.Plan {
        guard let db = linked.localStore.database else { return SnoozeReconciler.Plan() }
        do {
            let activeSnoozes = try await db.fetchActiveSnoozes()
            let activeReminders = try await db.fetchActiveReminders()
            let plan = SnoozeReconciler.reconcile(
                activeSnoozes: activeSnoozes,
                activeReminders: activeReminders,
                now: now()
            )
            for snooze in activeSnoozes where plan.snoozeIDsToFulfill.contains(snooze.id) {
                var fulfilled = snooze
                fulfilled.status = "fulfilled"
                try await db.upsertSnooze(fulfilled)
            }
            for reminder in activeReminders where plan.reminderIDsToFulfill.contains(reminder.id) {
                var surfaced = reminder
                surfaced.status = "surfaced"
                try await db.upsertReminder(surfaced)
            }
            resurfacedThreadIDs = plan.snoozeIDsToFulfill.compactMap { id in
                activeSnoozes.first(where: { $0.id == id })?.threadID
            }
            dueReminders = plan.reminderIDsToFulfill.compactMap { id in
                activeReminders.first(where: { $0.id == id })
            }
            // Mirror the release into the session-level snooze map so the
            // inbox unhides immediately without waiting for a reload.
            for threadID in resurfacedThreadIDs {
                linked.clearSnooze(threadID: threadID)
            }
            return plan
        } catch {
            linked.recordOutboxIssue("Snooze reconciliation failed: \(error.localizedDescription)")
            return SnoozeReconciler.Plan()
        }
    }
}
