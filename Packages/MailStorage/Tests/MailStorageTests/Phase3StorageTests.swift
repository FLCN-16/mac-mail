import Foundation
import MailCore
import Testing

@testable import MailStorage

/// Phase 3 storage coverage: rules engine condition matrix and idempotence
/// via verdict records (RUL-01–07), follow-up cancellation planning
/// (SCH-05), NL commitment persistence (SCH-06), and the MCP governance
/// policy (MCP-*, Docs/Low-Level-Architecture.md §7.2/§8).
@Suite("MailStorage Phase 3 Tests")
struct Phase3StorageTests {

    private func makeDatabase() throws -> MailDatabase {
        try MailDatabase()
    }

    /// Seeds the account/thread/message parents that workflow records
    /// reference by foreign key; `saveMessagesBatch` creates the thread row.
    private func seedParents(
        _ db: MailDatabase,
        threadID: String,
        messageID: String,
        accountID: String = "acc-1"
    ) async throws {
        try await db.upsertAccount(AccountRecord(
            id: accountID, provider: .gmail, displayName: "Test",
            email: "test@example.test", credentialRef: "kc-test"))
        try await db.saveMessagesBatch([
            PersistedMessageBatchItem(
                message: MessageRecord(
                    id: messageID,
                    accountID: accountID,
                    threadID: threadID,
                    fromName: "Alice",
                    fromAddress: "alice@example.test",
                    subject: "Hello",
                    snippet: "Body",
                    hasAttachments: false,
                    receivedAt: Date(timeIntervalSince1970: 1_796_000_000)
                ),
                threadCategory: "primary",
                folderMemberships: [],
                attachments: [],
                inlinePictures: [],
                senderAvatarURL: nil,
                senderAvatarMimeType: nil,
                senderAvatarData: nil,
                senderAvatarSourceKind: nil,
                isVerifiedBIMI: false
            )
        ])
    }

    private func rule(
        id: String = "r1",
        name: String = "Rule",
        conditions: RulesEngine.ConditionGroup,
        actions: [RulesEngine.Action],
        sortOrder: Int = 0,
        stopProcessing: Bool = false,
        enabled: Bool = true,
        accountScope: [String] = ["*"],
        version: Int = 1
    ) -> RuleRecord {
        RuleRecord(
            id: id,
            accountScope: accountScope,
            name: name,
            conditionTreeJSON: RulesEngine.encode(conditions),
            actionsJSON: RulesEngine.encode(actions),
            sortOrder: sortOrder,
            stopProcessing: stopProcessing,
            enabled: enabled,
            version: version
        )
    }

    private func context(
        subject: String = "Hello",
        from: String = "alice@example.test",
        to: [String] = ["me@example.test"],
        body: String = "Some body text",
        hasAttachment: Bool = false,
        isSubscription: Bool = false,
        category: String = "primary"
    ) -> RulesEngine.MessageContext {
        RulesEngine.MessageContext(
            subject: subject,
            from: from,
            to: to,
            body: body,
            hasAttachment: hasAttachment,
            isSubscription: isSubscription,
            category: category
        )
    }

    // MARK: - RulesEngine: condition matrix

    @Test("String conditions: contains, equals, startsWith, endsWith, regex")
    func stringConditions() {
        #expect(RulesEngine.matches(
            RulesEngine.Condition(field: .subject, op: .contains, value: "invoice"),
            context: context(subject: "Q4 Invoice attached")))
        #expect(RulesEngine.matches(
            RulesEngine.Condition(field: .from, op: .equals, value: "ALICE@example.test"),
            context: context(from: "alice@example.test")))
        #expect(RulesEngine.matches(
            RulesEngine.Condition(field: .subject, op: .startsWith, value: "q4"),
            context: context(subject: "Q4 Invoice attached")))
        #expect(RulesEngine.matches(
            RulesEngine.Condition(field: .subject, op: .endsWith, value: "ATTACHED"),
            context: context(subject: "Q4 Invoice attached")))
        #expect(RulesEngine.matches(
            RulesEngine.Condition(field: .body, op: .matchesRegex, value: "wire \\d+ to"),
            context: context(body: "please wire 4500 to the account")))
        #expect(!RulesEngine.matches(
            RulesEngine.Condition(field: .subject, op: .contains, value: "invoice"),
            context: context(subject: "Lunch?")))
    }

    @Test("Boolean and category conditions")
    func booleanConditions() {
        #expect(RulesEngine.matches(
            RulesEngine.Condition(field: .hasAttachment, op: .isTrue),
            context: context(hasAttachment: true)))
        #expect(RulesEngine.matches(
            RulesEngine.Condition(field: .isSubscription, op: .isFalse),
            context: context(isSubscription: false)))
        #expect(RulesEngine.matches(
            RulesEngine.Condition(field: .category, op: .equals, value: "promotions"),
            context: context(category: "promotions")))
        #expect(!RulesEngine.matches(
            RulesEngine.Condition(field: .category, op: .equals, value: "promotions"),
            context: context(category: "primary")))
    }

    @Test("Nested groups combine with all/any semantics")
    func nestedGroups() throws {
        let attachments = RulesEngine.Condition(field: .hasAttachment, op: .isTrue)
        let invoice = RulesEngine.Condition(field: .subject, op: .contains, value: "invoice")
        let newsletter = RulesEngine.Condition(field: .subject, op: .contains, value: "newsletter")

        let tree = RulesEngine.ConditionGroup(
            mode: .any,
            conditions: [],
            groups: [
                RulesEngine.ConditionGroup(mode: .all, conditions: [attachments, invoice]),
                RulesEngine.ConditionGroup(mode: .all, conditions: [newsletter])
            ])

        #expect(try RulesEngine.matches(tree, context: context(subject: "Invoice", hasAttachment: true)))
        #expect(try RulesEngine.matches(tree, context: context(subject: "Our newsletter", hasAttachment: false)))
        #expect(try !RulesEngine.matches(tree, context: context(subject: "Invoice", hasAttachment: false)))
    }

    @Test("Evaluate honors enablement and returns the decoded actions")
    func evaluate() {
        let enabled = rule(
            conditions: RulesEngine.ConditionGroup(conditions: [
                RulesEngine.Condition(field: .subject, op: .contains, value: "invoice")
            ]),
            actions: [.init(kind: .flag), .init(kind: .setCategory, parameter: "updates")])
        let evaluation = RulesEngine.evaluate(rule: enabled, context: context(subject: "Invoice from Acme"))
        #expect(evaluation.matched)
        #expect(evaluation.actions == [.init(kind: .flag), .init(kind: .setCategory, parameter: "updates")])

        let disabled = rule(
            conditions: RulesEngine.ConditionGroup(conditions: [
                RulesEngine.Condition(field: .subject, op: .contains, value: "invoice")
            ]),
            actions: [.init(kind: .flag)],
            enabled: false)
        #expect(!RulesEngine.evaluate(rule: disabled, context: context(subject: "Invoice from Acme")).matched)
    }

    @Test("Plan honors order, scope, stopProcessing, and already-executed rules")
    func plan() {
        let matching = rule(
            id: "match",
            conditions: RulesEngine.ConditionGroup(conditions: [RulesEngine.Condition(field: .from, op: .contains, value: "example.test")]),
            actions: [.init(kind: .flag)],
            sortOrder: 0)
        let later = rule(
            id: "later",
            conditions: RulesEngine.ConditionGroup(conditions: [RulesEngine.Condition(field: .from, op: .contains, value: "example.test")]),
            actions: [.init(kind: .markRead)],
            sortOrder: 1)
        let outOfScope = rule(
            id: "scope",
            conditions: RulesEngine.ConditionGroup(),
            actions: [.init(kind: .trash)],
            sortOrder: 2,
            accountScope: ["other-account"])

        // Out-of-scope rule skipped; both matching rules apply in order.
        var applied = RulesEngine.plan(rules: [later, matching, outOfScope], context: context(), accountID: "acc") { _ in false }
        #expect(applied.count == 2)
        #expect(applied.map(\.rule.id) == ["match", "later"])

        // A matched stopProcessing rule halts the remainder.
        let stopping = rule(
            id: "match",
            conditions: RulesEngine.ConditionGroup(conditions: [RulesEngine.Condition(field: .from, op: .contains, value: "example.test")]),
            actions: [.init(kind: .flag)],
            sortOrder: 0,
            stopProcessing: true)
        applied = RulesEngine.plan(rules: [stopping, later], context: context(), accountID: "acc") { _ in false }
        #expect(applied.count == 1)

        // Idempotence: a rule whose verdict is already recorded is skipped.
        let executed = Set(["match"])
        applied = RulesEngine.plan(rules: [matching, later], context: context(), accountID: "acc") { executed.contains($0.id) }
        #expect(applied.count == 1)
        #expect(applied.first?.rule.id == "later")
        #expect(applied.first?.evaluation.actions == [.init(kind: .markRead)])
    }

    @Test("Verdict records give end-to-end idempotence through the database")
    func verdictIdempotence() async throws {
        let db = try makeDatabase()
        try await seedParents(db, threadID: "t-9", messageID: "msg-9")
        let ruleRecord = rule(id: "rule-e2e", conditions: RulesEngine.ConditionGroup(), actions: [.init(kind: .flag)], version: 3)
        let ruleRecordWithVersion4 = rule(
            id: "rule-e2e",
            conditions: RulesEngine.ConditionGroup(),
            actions: [.init(kind: .markRead)],
            version: 4)
        try await db.upsertRule(ruleRecord)
        try await db.recordRuleVerdict(RuleVerdictRecord(
            ruleID: "rule-e2e", ruleVersion: 3, messageID: "msg-9", matched: true, outcome: "matched_applied"))

        let executed = try await db.hasRuleExecuted(ruleID: "rule-e2e", ruleVersion: 3, messageID: "msg-9")
        #expect(executed)
        // A new rule version re-arms evaluation on the same message.
        #expect(try await db.hasRuleExecuted(ruleID: "rule-e2e", ruleVersion: 4, messageID: "msg-9") == false)
        // The engine skips the executed rule and only re-runs the new version.
        let applied = RulesEngine.plan(
            rules: [ruleRecord, ruleRecordWithVersion4],
            context: context(),
            accountID: "acc"
        ) { $0.version == 3 ? executed : false }
        #expect(applied.count == 1)
        #expect(applied.first?.evaluation.actions == [.init(kind: .markRead)])
    }

    // MARK: - FollowUpPlanner

    private func reminder(
        id: String = "rem-1",
        threadID: String = "t-1",
        accountID: String = "acc-1",
        status: String = "active",
        policy: String = "any_external_reply"
    ) -> ReminderRecord {
        ReminderRecord(
            id: id, threadID: threadID, accountID: accountID,
            dueAt: Date(timeIntervalSince1970: 1_800_000_000),
            qualifyingPolicy: policy, status: status)
    }

    private func incoming(
        threadID: String = "t-1",
        accountID: String = "acc-1",
        from: String = "client@example.test",
        isFromMe: Bool = false
    ) -> FollowUpPlanner.Incoming {
        FollowUpPlanner.Incoming(
            messageID: "m-new", accountID: accountID, threadID: threadID,
            fromAddress: from, isFromMe: isFromMe)
    }

    @Test("An external reply cancels the reminder on its thread")
    func externalReplyCancels() {
        let plan = FollowUpPlanner.plan(
            activeReminders: [reminder()],
            incoming: incoming(),
            ownAddresses: ["me@example.test"])
        #expect(plan == ["rem-1"])
    }

    @Test("Own outbound echo never counts as the awaited reply")
    func ownEchoDoesNotCancel() {
        let plan = FollowUpPlanner.plan(
            activeReminders: [reminder()],
            incoming: incoming(from: "me@example.test", isFromMe: true),
            ownAddresses: ["me@example.test"])
        #expect(plan.isEmpty)
    }

    @Test("Cross-thread, cross-account, and non-active reminders are untouched")
    func unrelatedRemindersSurvive() {
        let reminders = [
            reminder(id: "other-thread", threadID: "t-2"),
            reminder(id: "other-account", accountID: "acc-2"),
            reminder(id: "already-surfaced", status: "surfaced")
        ]
        let plan = FollowUpPlanner.plan(activeReminders: reminders, incoming: incoming(), ownAddresses: [])
        #expect(plan.isEmpty)
    }

    @Test("Unknown qualifying policies fail closed")
    func unknownPolicyFailsClosed() {
        let plan = FollowUpPlanner.plan(
            activeReminders: [reminder(policy: "carrier_pigeon")],
            incoming: incoming(),
            ownAddresses: [])
        #expect(plan.isEmpty)
    }

    // MARK: - Commitments (SCH-06)

    @Test("Parsed NL dates persist into promise and autopilot records")
    func commitmentPersistence() async throws {
        let db = try makeDatabase()
        try await seedParents(db, threadID: "t-1", messageID: "m-1")
        let now = Date(timeIntervalSince1970: 1_796_613_600)
        let parse = try #require(CommitmentDateParser.firstDate(
            in: "I'll send the signed PDF by end of week",
            now: now, calendar: .current, locale: Locale(identifier: "en_US_POSIX")))

        let promise = PromiseRecord(
            threadID: "t-1", messageID: "m-1", accountID: "acc-1",
            owner: "me", description: "Send the signed PDF",
            dueAt: parse.date)
        try await db.upsertPromise(promise)
        let stored = try await db.fetchPromises(accountID: "acc-1")
        #expect(stored.count == 1)
        #expect(stored.first?.dueAt != nil)

        let item = AutopilotItemRecord(
            threadID: "t-1", accountID: "acc-1", actionType: "draft_commitment",
            rationale: "Commitment detected: " + parse.matchedText)
        try await db.upsertAutopilotItem(item)
        #expect(try await db.fetchAutopilotItems(accountID: "acc-1", status: "pending_review").count == 1)
    }

    // MARK: - AgentGovernancePolicy

    private func grant(
        scopes: [String],
        accounts: [String] = [],
        enabled: Bool = true,
        revoked: Bool = false
    ) -> AgentGrantRecord {
        AgentGrantRecord(
            clientName: "Test Client", permittedAccountIDs: accounts,
            scopes: scopes, enabled: enabled,
            revokedAt: revoked ? Date(timeIntervalSince1970: 1_796_000_000) : nil)
    }

    @Test("Read and draft tools run under a default search/draft grant")
    func defaultScopes() {
        let defaultGrant = grant(scopes: ["search", "draft"])
        #expect(AgentGovernancePolicy.decide(grants: [defaultGrant], tool: "search_messages", accountID: "acc-1") == .allowed)
        #expect(AgentGovernancePolicy.decide(grants: [defaultGrant], tool: "create_draft", accountID: "acc-1") == .allowed)
        // Mutations need the mutate scope, which the default grant omits.
        #expect(AgentGovernancePolicy.decide(grants: [defaultGrant], tool: "archive", accountID: "acc-1") == .denied)
    }

    @Test("No action without an active grant")
    func noGrantNoAction() {
        #expect(AgentGovernancePolicy.decide(grants: [], tool: "search_messages", accountID: "acc-1") == .denied)
        // Disabled or revoked grants do not count.
        #expect(AgentGovernancePolicy.decide(grants: [grant(scopes: ["search"], enabled: false)], tool: "get_thread", accountID: "acc-1") == .denied)
        #expect(AgentGovernancePolicy.decide(grants: [grant(scopes: ["search"], revoked: true)], tool: "get_thread", accountID: "acc-1") == .denied)
        // Account-scoped grants exclude other accounts.
        #expect(AgentGovernancePolicy.decide(grants: [grant(scopes: ["search"], accounts: ["acc-2"])], tool: "get_thread", accountID: "acc-1") == .denied)
        #expect(AgentGovernancePolicy.decide(grants: [grant(scopes: ["search"], accounts: ["acc-1"])], tool: "get_thread", accountID: "acc-1") == .allowed)
    }

    @Test("Approval-tier tools escalate even when granted; prohibited tools are denied outright")
    func approvalTiers() {
        let everything = grant(scopes: ["search", "draft", "mutate"])
        #expect(AgentGovernancePolicy.decide(grants: [everything], tool: "send_draft", accountID: "acc-1") == .approvalRequired)
        #expect(AgentGovernancePolicy.decide(grants: [everything], tool: "create_rule", accountID: "acc-1") == .approvalRequired)
        #expect(AgentGovernancePolicy.decide(grants: [everything], tool: "delete_message", accountID: "acc-1") == .denied)
        #expect(AgentGovernancePolicy.decide(grants: [everything], tool: "modify_grants", accountID: "acc-1") == .denied)
    }

    @Test("Bulk mutations above the threshold escalate to approval")
    func bulkEscalation() {
        let everything = grant(scopes: ["search", "draft", "mutate"])
        #expect(AgentGovernancePolicy.decide(grants: [everything], tool: "set_flag", accountID: "acc-1", bulkCount: 25) == .allowed)
        #expect(AgentGovernancePolicy.decide(grants: [everything], tool: "set_flag", accountID: "acc-1", bulkCount: 26) == .approvalRequired)
    }

    @Test("Payload hashes are stable and differ per payload")
    func payloadHash() {
        let a = AgentGovernancePolicy.payloadHash(of: #"{"draftID":"d-1"}"#)
        let b = AgentGovernancePolicy.payloadHash(of: #"{"draftID":"d-1"}"#)
        let c = AgentGovernancePolicy.payloadHash(of: #"{"draftID":"d-2"}"#)
        #expect(a == b)
        #expect(a != c)
        #expect(a.count == 64)
    }

    @Test("Governance round-trip through the database grants, requests, and audits")
    func governancePersistence() async throws {
        let db = try makeDatabase()
        try await seedParents(db, threadID: "t-1", messageID: "m-1")
        let theGrant = grant(scopes: ["search", "draft"])
        try await db.upsertAgentGrant(theGrant)
        #expect(try await db.fetchAgentGrants().count == 1)

        let payload = #"{"draftID":"d-1","subject":"Signed PDF"}"#
        let decision = AgentGovernancePolicy.decide(grants: [theGrant], tool: "send_draft", accountID: "acc-1")
        #expect(decision == .approvalRequired)

        let request = AgentRequestRecord(
            grantID: theGrant.id, actionType: "send_draft", accountID: "acc-1",
            targetRef: "draft:d-1", payloadJSON: payload,
            payloadHash: AgentGovernancePolicy.payloadHash(of: payload),
            status: "pending", expiresAt: Date(timeIntervalSince1970: 1_796_700_000))
        try await db.upsertAgentRequest(request)
        #expect(try await db.fetchPendingAgentRequests().count == 1)

        // Resolution clears the pending queue; activity rows are append-only.
        var approved = request
        approved.status = "approved"
        approved.resolvedAt = .now
        try await db.upsertAgentRequest(approved)
        #expect(try await db.fetchPendingAgentRequests().isEmpty)

        try await db.logAgentActivity(AgentActivityRecord(
            actor: "mcp:test-client", action: "send_draft", accountID: "acc-1",
            targetRefs: ["draft:d-1"], outcome: "approved", redactedMetadataJSON: "{}"))
        let activity = try await db.fetchAgentActivity()
        #expect(activity.count == 1)
        #expect(activity.first?.outcome == "approved")
    }
}
