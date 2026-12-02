import Foundation
import MailStorage
import Testing

/// Pure-planner coverage for the snooze/reminder reconciler (INB-08, SCH-03),
/// clock-injected.
struct SnoozeReconcilerTests {

    private func job(
        _ id: String,
        status: OutboxStatus,
        undoUntil: Date? = nil,
        scheduledAt: Date? = nil,
        createdAt: Date = Date(timeIntervalSince1970: 0)
    ) -> OutboxJobRecord {
        OutboxJobRecord(
            id: id, draftID: "draft-\(id)", accountID: "acc",
            payloadSnapshotJSON: "{}", payloadHash: "h",
            status: status, undoUntil: undoUntil, scheduledAt: scheduledAt,
            createdAt: createdAt
        )
    }

    // MARK: - OutboxPipeline

    @Test("Undo-window jobs promote to queued only after the window elapses")
    func undoWindowPromotion() {
        let now = Date(timeIntervalSince1970: 1_000)
        let waiting = job("waiting", status: .undoWindow, undoUntil: now.addingTimeInterval(10))
        let ready = job("ready", status: .undoWindow, undoUntil: now.addingTimeInterval(-10))

        let plan = OutboxPipeline.plan(for: [waiting, ready], now: now)

        #expect(plan == [.promoteToQueued(recordID: "ready")])
    }

    @Test("Scheduled jobs promote when their time arrives; future ones wait")
    func scheduledPromotion() {
        let now = Date(timeIntervalSince1970: 2_000)
        let future = job("future", status: .scheduled, scheduledAt: now.addingTimeInterval(60))
        let due = job("due", status: .scheduled, scheduledAt: now)

        let plan = OutboxPipeline.plan(for: [future, due], now: now)

        #expect(plan == [.promoteToQueued(recordID: "due")])
    }

    @Test("Queued jobs are claimed oldest-first; sent and failed are left alone")
    func queuedOrderAndTerminalStates() {
        let now = Date(timeIntervalSince1970: 3_000)
        let older = job("older", status: .queued, createdAt: Date(timeIntervalSince1970: 10))
        let newer = job("newer", status: .queued, createdAt: Date(timeIntervalSince1970: 20))
        let done = job("done", status: .sent, createdAt: Date(timeIntervalSince1970: 5))
        let failed = job("failed", status: .failed, createdAt: Date(timeIntervalSince1970: 6))

        let plan = OutboxPipeline.plan(for: [newer, done, older, failed], now: now)

        #expect(plan == [.beginSending(recordID: "older"), .beginSending(recordID: "newer")])
    }

    @Test("An idle outbox produces no transitions")
    func idleOutbox() {
        let now = Date(timeIntervalSince1970: 4_000)
        let jobs = [
            job("a", status: .undoWindow, undoUntil: now.addingTimeInterval(30)),
            job("b", status: .scheduled, scheduledAt: now.addingTimeInterval(90)),
        ]
        #expect(OutboxPipeline.plan(for: jobs, now: now).isEmpty)
    }

    // MARK: - SnoozeReconciler

    private func snooze(_ id: String, wakeAt: Date, status: String = "active") -> SnoozeRecord {
        SnoozeRecord(id: id, threadID: "thread-\(id)", accountID: "acc", wakeAt: wakeAt, status: status)
    }

    private func reminder(_ id: String, dueAt: Date, status: String = "active") -> ReminderRecord {
        ReminderRecord(id: id, threadID: "thread-\(id)", accountID: "acc", dueAt: dueAt, status: status)
    }

    @Test("Reconciler fulfills due snoozes and reminders, ignoring future and non-active rows")
    func reconcilerPlansDueRecords() {
        let now = Date(timeIntervalSince1970: 10_000)
        let pastSnooze = snooze("s1", wakeAt: now.addingTimeInterval(-5))
        let futureSnooze = snooze("s2", wakeAt: now.addingTimeInterval(500))
        let closedSnooze = snooze("s3", wakeAt: now.addingTimeInterval(-5), status: "fulfilled")
        let dueReminder = reminder("r1", dueAt: now)
        let laterReminder = reminder("r2", dueAt: now.addingTimeInterval(60))

        let plan = SnoozeReconciler.reconcile(
            activeSnoozes: [futureSnooze, closedSnooze, pastSnooze],
            activeReminders: [laterReminder, dueReminder],
            now: now
        )

        #expect(plan.snoozeIDsToFulfill == ["s1"])
        #expect(plan.reminderIDsToFulfill == ["r1"])
        #expect(!plan.isEmpty)
    }

    @Test("Reconciler returns an empty plan when nothing is due")
    func reconcilerIdle() {
        let now = Date(timeIntervalSince1970: 20_000)
        let plan = SnoozeReconciler.reconcile(
            activeSnoozes: [snooze("s", wakeAt: now.addingTimeInterval(1))],
            activeReminders: [reminder("r", dueAt: now.addingTimeInterval(1))],
            now: now
        )
        #expect(plan.isEmpty)
    }
}
