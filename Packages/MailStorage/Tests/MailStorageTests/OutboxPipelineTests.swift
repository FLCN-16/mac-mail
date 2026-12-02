import Foundation
import MailStorage
import Testing

/// Pure-planner coverage for the outbox send pipeline (CMP-09, CMP-10, SCH-01/02), clock-injected.
struct OutboxPipelineTests {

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

}
