import Foundation
import Testing

@testable import MailCore

/// Phase 2 pure-logic coverage: reply-identity resolution (ACC-04), template
/// variable rendering (CMP-06), search-result merging (SRC-02/07), date
/// grouping (INB-09), and bulk-apply reporting (INB-10).
struct Phase2WorkflowLogicTests {
    // MARK: - IdentityResolution (ACC-04)

    @Test func resolvePicksDirectRecipientIdentity() {
        let resolved = IdentityResolution.resolve(
            identities: ["work@acme.co", "alias@personal.dev"],
            toRecipients: ["Alias <alias@personal.dev>"],
            ccRecipients: []
        )
        #expect(resolved == "alias@personal.dev")
    }

    @Test func resolvePicksDomainMatchWhenNoDirectRecipient() {
        let resolved = IdentityResolution.resolve(
            identities: ["team@acme.co", "other@personal.dev"],
            toRecipients: ["client@acme.co"],
            ccRecipients: []
        )
        #expect(resolved == "team@acme.co")
    }

    @Test func resolvePrefersDirectRecipientOverDomainMatch() {
        let resolved = IdentityResolution.resolve(
            identities: ["team@acme.co", "direct@acme.co"],
            toRecipients: ["Direct <direct@acme.co>", "client@acme.co"]
        )
        #expect(resolved == "direct@acme.co")
    }

    @Test func resolveFallsBackToFirstIdentityAndNormalizes() {
        let resolved = IdentityResolution.resolve(
            identities: ["  Fallback@Example.COM "],
            toRecipients: ["stranger@elsewhere.io"],
            ccRecipients: ["also@elsewhere.io"]
        )
        #expect(resolved == "fallback@example.com")
    }

    @Test func resolveWithNoIdentitiesReturnsNil() {
        #expect(IdentityResolution.resolve(identities: [], toRecipients: ["a@b.co"]) == nil)
    }

    @Test func resolveSearchesCCRecipientsToo() {
        let resolved = IdentityResolution.resolve(
            identities: ["cc@acme.co", "x@y.io"],
            toRecipients: ["someone@elsewhere.io"],
            ccRecipients: ["Cc <cc@acme.co>"]
        )
        #expect(resolved == "cc@acme.co")
    }

    // MARK: - TemplateRenderer (CMP-06)

    @Test func renderFillsKnownVariables() {
        let out = TemplateRenderer.render(
            "Hi {{recipient}}, thanks — {{sender}} on {{date}} at {{time}} re {{subject}}.",
            variables: [
                "recipient": "Ada", "sender": "Grace", "date": "2026-12-02",
                "time": "10:00", "subject": "Hello"
            ]
        )
        #expect(out == "Hi Ada, thanks — Grace on 2026-12-02 at 10:00 re Hello.")
    }

    @Test func renderBlanksUnknownVariables() {
        let out = TemplateRenderer.render("Hi {{recipient}}{{typo}}!", variables: ["recipient": "Ada"])
        #expect(out == "Hi Ada!")
    }

    @Test func unfilledVariablesListsMissingKeysOnly() {
        let unfilled = TemplateRenderer.unfilledVariables(
            in: "Hello {{recipient}} on {{date}} and {{madeUp}}",
            variables: ["recipient": "Ada"]
        )
        #expect(unfilled == ["date"])
    }

    // MARK: - SearchMerger (SRC-02/07)

    @Test func mergeDedupesRemoteHitsByInternetMessageID() {
        let merged = SearchMerger.merge(
            localIDs: ["local-1"],
            localInternetMessageIDs: ["<abc@example.com>"],
            remote: [
                SearchMerger.RemoteHit(accountID: "a", internetMessageID: "<ABC@example.com>", subject: "Same", sender: "s@x.io"),
                SearchMerger.RemoteHit(accountID: "a", internetMessageID: "<other@example.com>", subject: "Other", sender: "s@x.io")
            ]
        )
        #expect(merged.local.count == 1)
        #expect(merged.remoteOnly.count == 1)
        #expect(merged.remoteOnly.first?.subject == "Other")
        #expect(merged.coverageLabel == "Local + server")
    }

    @Test func mergeDedupesRemoteRemoteDuplicates() {
        let merged = SearchMerger.merge(
            localIDs: [],
            localInternetMessageIDs: [],
            remote: [
                SearchMerger.RemoteHit(accountID: "a", subject: "Digest", sender: "n@x.io"),
                SearchMerger.RemoteHit(accountID: "a", subject: "digest", sender: "N@X.IO")
            ]
        )
        #expect(merged.remoteOnly.count == 1)
    }

    @Test func mergeSortsRemoteOnlyNewestFirstAndCapsLimit() {
        let older = Date(timeIntervalSince1970: 1_000_000_000)
        let newer = Date(timeIntervalSince1970: 1_100_000_000)
        let hits = (0..<6).map { i in
            SearchMerger.RemoteHit(
                accountID: "a", subject: "Hit \(i)", sender: "s@x.io",
                received: i.isMultiple(of: 2) ? newer : older
            )
        }
        let merged = SearchMerger.merge(localIDs: [], localInternetMessageIDs: [], remote: hits, limit: 3)
        #expect(merged.remoteOnly.count == 3)
        #expect(merged.remoteOnly.first?.received == newer)
    }

    @Test func mergeWithNoRemoteReportsLocalCoverage() {
        let merged = SearchMerger.merge(localIDs: ["l1"], localInternetMessageIDs: [nil], remote: [])
        #expect(merged.remoteOnly.isEmpty)
        #expect(merged.coverageLabel == "Local")
    }

    // MARK: - DateGrouper (INB-09)

    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func dayStart(_ offsetDays: Int, from now: Date, hour: Int = 9) -> Date {
        let day = Self.calendar.date(byAdding: .day, value: offsetDays, to: Self.calendar.startOfDay(for: now))!
        return Self.calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
    }

    @Test func bucketUsesStartOfDayComparisons() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(DateGrouper.bucket(for: dayStart(0, from: now, hour: 23), now: now, calendar: Self.calendar) == .today)
        #expect(DateGrouper.bucket(for: dayStart(-1, from: now, hour: 0), now: now, calendar: Self.calendar) == .yesterday)
        #expect(DateGrouper.bucket(for: dayStart(-5, from: now), now: now, calendar: Self.calendar) == .thisWeek)
        #expect(DateGrouper.bucket(for: dayStart(-10, from: now), now: now, calendar: Self.calendar) == .thisMonth)
        #expect(DateGrouper.bucket(for: dayStart(-400, from: now), now: now, calendar: Self.calendar) == .older)
    }

    @Test func groupOrdersBucketsAndKeepsItemsWithinBucket() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let items: [(date: Date, id: String)] = [
            (dayStart(-400, from: now), "old"),
            (dayStart(0, from: now), "today-1"),
            (dayStart(-1, from: now), "yesterday"),
            (dayStart(0, from: now), "today-2")
        ]
        let grouped = DateGrouper.group(items, now: now, calendar: Self.calendar)
        #expect(grouped.map(\.bucket) == [.today, .yesterday, .older])
        #expect(grouped.first { $0.bucket == .today }?.ids == ["today-1", "today-2"])
    }

    // MARK: - BulkApply (INB-10)

    @Test func applyCollectsAllSuccessesAndReportsSummary() {
        let outcome = BulkApply.apply(["a", "b", "c"]) { _ in }
        #expect(outcome.succeeded)
        #expect(outcome.applied == ["a", "b", "c"])
        #expect(outcome.summary == "Applied to 3 messages")
    }

    @Test func applyContinuesAfterPerItemFailureAndReportsReasons() {
        let outcome = BulkApply.apply(["a", "bad", "c"]) { id in
            if id == "bad" { throw MailCoreImportTestError.boom }
        }
        #expect(!outcome.succeeded)
        #expect(outcome.applied == ["a", "c"])
        #expect(outcome.failures.count == 1)
        #expect(outcome.failures.first?.id == "bad")
        #expect(outcome.failures.first?.reason.isEmpty == false)
        #expect(outcome.summary == "2 applied, 1 failed")
    }

    @Test func singularSummaryForSingleMessage() {
        let outcome = BulkApply.apply(["a"]) { _ in }
        #expect(outcome.summary == "Applied to 1 message")
    }
}

enum MailCoreImportTestError: Error { case boom }
