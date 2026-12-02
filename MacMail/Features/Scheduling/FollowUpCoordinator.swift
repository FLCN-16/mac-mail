import Foundation
import MailCore
import MailStorage
import Observation

/// App-layer follow-up coordination (SCH-04/05/06, INB-05): cancels waiting
/// reminders when a qualifying reply arrives, and turns natural-language
/// commitments into `PromiseRecord` / `AutopilotItemRecord` rows.
///
/// Pure decisions live in `FollowUpPlanner` and `CommitmentDateParser`; this
/// store only owns persistence and mutation routing.
@MainActor
@Observable
final class FollowUpCoordinator {
    private(set) var cancelledReminderCount = 0
    private(set) var lastError: String?

    private let linked: LinkedAccounts
    private var ingestObserverID: UUID?

    init(linked: LinkedAccounts) {
        self.linked = linked
    }

    /// Registers the ingest hook (same channel the rules engine uses).
    func startObservingIngest() {
        guard ingestObserverID == nil else { return }
        ingestObserverID = linked.localStore.addIngestObserver { [weak self] messages in
            guard let self else { return }
            Task { await self.handleIngest(messages) }
        }
    }

    // MARK: - Reminder cancellation (SCH-05)

    private func handleIngest(_ messages: [LocalMailStore.IngestedMessage]) async {
        guard let database = linked.localStore.database, !messages.isEmpty else { return }
        do {
            let activeReminders = try await database.fetchActiveReminders()
            guard !activeReminders.isEmpty else { return }
            let own = await ownAddressSet()
            for message in messages {
                let incoming = FollowUpPlanner.Incoming(
                    messageID: message.record.id,
                    accountID: message.record.accountID,
                    threadID: message.threadID,
                    fromAddress: message.record.fromAddress,
                    isFromMe: own.contains(message.record.fromAddress.trimmingCharacters(in: .whitespaces).lowercased())
                )
                for reminderID in FollowUpPlanner.plan(activeReminders: activeReminders, incoming: incoming, ownAddresses: own) {
                    guard let reminder = activeReminders.first(where: { $0.id == reminderID }) else { continue }
                    var cancelled = reminder
                    cancelled.status = "cancelled"
                    try await database.upsertReminder(cancelled)
                    cancelledReminderCount += 1
                }
            }
            lastError = nil
        } catch {
            lastError = "Follow-up reconciliation failed: \(error.localizedDescription)"
        }
    }

    /// Account addresses plus every alias identity — mail from any of them is
    /// "ours", never the awaited external reply.
    private func ownAddressSet() async -> Set<String> {
        var addresses = Set(linked.accounts.map { $0.address.trimmingCharacters(in: .whitespaces).lowercased() })
        guard let database = linked.localStore.database else { return addresses }
        for account in linked.accounts {
            if let identities = try? await database.fetchIdentities(accountID: account.id) {
                addresses.formUnion(identities.map { $0.address.lowercased() })
            }
        }
        return addresses
    }

    // MARK: - Commitments (SCH-06)

    /// Detects the first natural-language date in `description` and persists
    /// an open promise. Returns nil when no date parses or persistence fails;
    /// `lastError` carries the failure.
    @discardableResult
    func trackCommitment(
        description: String,
        threadID: String,
        messageID: String,
        accountID: String,
        owner: String,
        now: Date = .now,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) async -> PromiseRecord? {
        guard let database = linked.localStore.database else { return nil }
        guard let parse = CommitmentDateParser.firstDate(in: description, now: now, calendar: calendar, locale: locale) else {
            return nil
        }
        let promise = PromiseRecord(
            threadID: threadID,
            messageID: messageID,
            accountID: accountID,
            owner: owner,
            description: description,
            dueAt: parse.date,
            status: "open"
        )
        do {
            try await database.upsertPromise(promise)
            lastError = nil
            return promise
        } catch {
            lastError = "Could not record commitment: \(error.localizedDescription)"
            return nil
        }
    }

    /// Queues an agent-suggested action for later (semi-autonomous) execution,
    /// keeping its inverse operation for undo.
    func queueAutopilotItem(
        threadID: String,
        accountID: String,
        actionType: String,
        rationale: String,
        draftID: String? = nil,
        inverseOpJSON: String? = nil
    ) async {
        guard let database = linked.localStore.database else { return }
        let item = AutopilotItemRecord(
            threadID: threadID,
            accountID: accountID,
            actionType: actionType,
            draftID: draftID,
            rationale: rationale,
            status: "queued",
            inverseOpJSON: inverseOpJSON
        )
        do {
            try await database.upsertAutopilotItem(item)
            lastError = nil
        } catch {
            lastError = "Could not queue autopilot item: \(error.localizedDescription)"
        }
    }
}
