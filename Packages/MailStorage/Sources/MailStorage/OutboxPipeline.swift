import Foundation

/// Pure state machine for the outbox send pipeline (CMP-09, CMP-10, SCH-01/02).
///
/// Given the current job set and "now", produces the transitions to apply.
/// The dispatcher in the app target executes them; MailStorage tests verify
/// the transition logic directly with an injected clock value.
public enum OutboxPipeline {

    public enum Transition: Equatable, Sendable {
        /// An undo window elapsed (SCH-01) or a scheduled time arrived
        /// (SCH-02): the job becomes eligible to send now.
        case promoteToQueued(recordID: String)
        /// A queued job is claimed for sending.
        case beginSending(recordID: String)
        /// The transport reported success.
        case completeSent(recordID: String)
        /// The transport failed; the draft is kept and the error recorded.
        case failSending(recordID: String, error: String)
    }

    /// Plans one dispatch pass over `jobs`, oldest first.
    public static func plan(for jobs: [OutboxJobRecord], now: Date) -> [Transition] {
        var transitions: [Transition] = []
        let ordered = jobs.sorted {
            ($0.scheduledAt ?? $0.createdAt) < ($1.scheduledAt ?? $1.createdAt)
        }
        for job in ordered {
            switch job.status {
            case .undoWindow:
                if let until = job.undoUntil, until <= now {
                    transitions.append(.promoteToQueued(recordID: job.id))
                }
            case .scheduled:
                if let at = job.scheduledAt, at <= now {
                    transitions.append(.promoteToQueued(recordID: job.id))
                }
            case .queued:
                transitions.append(.beginSending(recordID: job.id))
            case .sending, .sent, .failed, .unknown:
                continue
            }
        }
        return transitions
    }
}
