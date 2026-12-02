import Foundation
import MailStorage
import Observation

/// App-layer home for the rules engine (RUL-01–07): loads rules, evaluates
/// them against newly ingested messages through the `LocalMailStore` ingest
/// observer, records idempotence verdicts, and supports retroactive runs.
///
/// Execution is local-first and reuses `LinkedAccounts` mutations so flag /
/// read / archive / trash state flows into the server-truth retry queue.
@MainActor
@Observable
final class RulesStore {
    private(set) var rules: [RuleRecord] = []
    private(set) var lastRunError: String?
    private(set) var lastRunAt: Date?
    private(set) var evaluationsThisSession = 0

    private let linked: LinkedAccounts
    private var ingestObserverID: UUID?

    init(linked: LinkedAccounts) {
        self.linked = linked
    }

    /// Registers the ingest hook. Safe to call repeatedly; the app does it on
    /// window appear.
    func startObservingIngest() {
        guard ingestObserverID == nil else { return }
        ingestObserverID = linked.localStore.addIngestObserver { [weak self] messages in
            guard let self else { return }
            Task { await self.handleIngest(messages) }
        }
    }

    func refresh() async {
        guard let database = linked.localStore.database else { return }
        do {
            rules = try await database.fetchRules()
            lastRunError = nil
        } catch {
            lastRunError = "Could not load rules: \(error.localizedDescription)"
        }
    }

    // MARK: - CRUD

    func upsert(_ rule: RuleRecord) async {
        guard let database = linked.localStore.database else { return }
        do {
            try await database.upsertRule(rule)
            await refresh()
        } catch {
            lastRunError = "Could not save rule: \(error.localizedDescription)"
        }
    }

    func delete(_ rule: RuleRecord) async {
        guard let database = linked.localStore.database else { return }
        do {
            try await database.deleteRule(id: rule.id)
            await refresh()
        } catch {
            lastRunError = "Could not delete rule: \(error.localizedDescription)"
        }
    }

    /// Reorders after a drag; sort order decides evaluation priority.
    func move(fromOffsets: IndexSet, toOffset: Int) async {
        var reordered = rules
        reordered.move(fromOffsets: fromOffsets, toOffset: toOffset)
        for (index, var rule) in reordered.enumerated() {
            guard rule.sortOrder != index else { continue }
            rule.sortOrder = index
            await upsert(rule)
        }
        await refresh()
    }

    func setEnabled(_ enabled: Bool, for rule: RuleRecord) async {
        var updated = rule
        updated.enabled = enabled
        updated.version += 1
        updated.updatedAt = .now
        await upsert(updated)
    }

    // MARK: - Evaluation

    /// Reacts to a persisted batch. Each message is evaluated exactly once per
    /// rule version — verdict records short-circuit duplicates.
    private func handleIngest(_ messages: [LocalMailStore.IngestedMessage]) async {
        guard !messages.isEmpty else { return }
        do {
            let allRules = try await fetchRules()
            guard !allRules.isEmpty else { return }
            for message in messages {
                await run(allRules, on: message, force: false)
            }
            lastRunAt = .now
        } catch {
            lastRunError = "Rule evaluation failed: \(error.localizedDescription)"
        }
    }

    /// Retroactive run (RUL-06): re-evaluate stored messages on demand. With
    /// `force` the verdict idempotence check is bypassed and the new verdicts
    /// are recorded as manual overrides.
    func runRetroactively(threadIDs: [String], force: Bool = false) async {
        guard let database = linked.localStore.database else { return }
        do {
            let allRules = try await fetchRules()
            for threadID in threadIDs {
                let messages = try await database.fetchMessages(threadID: threadID)
                guard let latest = messages.sorted(by: { $0.receivedAt < $1.receivedAt }).last else { continue }
                let category = linked.localStore.threadCategoryByThreadID[threadID] ?? "primary"
                await run(
                    allRules,
                    on: LocalMailStore.IngestedMessage(record: latest, threadID: threadID, category: category),
                    force: force
                )
            }
            lastRunAt = .now
        } catch {
            lastRunError = "Retroactive run failed: \(error.localizedDescription)"
        }
    }

    private func fetchRules() async throws -> [RuleRecord] {
        guard let database = linked.localStore.database else { return [] }
        return try await database.fetchRules()
    }

    private func run(_ allRules: [RuleRecord], on message: LocalMailStore.IngestedMessage, force: Bool) async {
        guard let database = linked.localStore.database else { return }

        do {
            // Pre-resolve idempotence per rule version so the pure planner
            // stays synchronous.
            var executed: Set<String> = []
            if !force {
                for rule in allRules {
                    let done = try await database.hasRuleExecuted(
                        ruleID: rule.id,
                        ruleVersion: rule.version,
                        messageID: message.record.id
                    )
                    if done { executed.insert("\(rule.id):\(rule.version)") }
                }
            }

            let context = RulesEngine.MessageContext(message: message.record, category: message.category)
            let applied = RulesEngine.plan(
                rules: allRules,
                context: context,
                accountID: message.record.accountID
            ) { executed.contains("\($0.id):\($0.version)") }

            for pair in applied {
                await apply(pair.evaluation, of: pair.rule, to: message)
                try await database.recordRuleVerdict(
                    RuleVerdictRecord(
                        ruleID: pair.rule.id,
                        ruleVersion: pair.rule.version,
                        messageID: message.record.id,
                        matched: pair.evaluation.matched,
                        verdictJSON: "{}",
                        outcome: "matched_applied",
                        isManualOverride: force
                    )
                )
                evaluationsThisSession += 1
            }
            lastRunError = nil
        } catch {
            lastRunError = "Rule run failed on \(message.record.subject): \(error.localizedDescription)"
        }
    }

    /// Applies one evaluation's actions through the existing mutation paths
    /// (server-truth queue included). Failures surface via `lastRunError`
    /// rather than being swallowed.
    private func apply(_ evaluation: RulesEngine.Evaluation, of rule: RuleRecord, to message: LocalMailStore.IngestedMessage) async {
        for action in evaluation.actions {
            switch action.kind {
            case .markRead:
                linked.setUnread(message.record.id, unread: false)
            case .flag:
                linked.setFlagged(message.record.id, flagged: true)
            case .archive:
                linked.setArchived(message.record.id, archived: true)
            case .trash:
                linked.setTrashed(message.record.id, trashed: true)
            case .markForReply:
                linked.markForReply(message.record.id, marked: true)
            case .setCategory:
                let category = action.parameter ?? "primary"
                await linked.localStore.setCategory(category, forThread: message.threadID)
            case .assignTag:
                guard let tagID = action.parameter else { continue }
                do {
                    try await linked.localStore.database?.assignTag(tagID, toThread: message.threadID, assignedBy: "rule:\(rule.id)")
                } catch {
                    lastRunError = "Could not assign tag: \(error.localizedDescription)"
                }
            }
        }
    }
}
