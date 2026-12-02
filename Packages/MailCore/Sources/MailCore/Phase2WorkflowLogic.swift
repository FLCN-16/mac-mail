import Foundation

// MARK: - Phase 2 pure logic: identity resolution, template rendering,
// search-result merging, date grouping, and bulk-apply reporting.

/// Reply-identity resolution (ACC-04): pick the sending identity for a reply.
///
/// Pure and testable — the app layer calls this with the identities of the
/// account the reply is being sent from.
public enum IdentityResolution {
    /// Chooses the identity that best matches the reply context:
    /// 1. an identity whose address is a direct recipient of the incoming message,
    /// 2. an identity whose domain matches a recipient's domain,
    /// 3. otherwise the account's default identity,
    /// 4. otherwise the first identity.
    public static func resolve(identities: [String], toRecipients: [String], ccRecipients: [String] = []) -> String? {
        let normalizedTo = recipients(from: toRecipients)
        let normalizedCC = recipients(from: ccRecipients)
        let all = normalizedTo + normalizedCC

        if let direct = identities.first(where: { identity in
            let n = normalize(identity)
            return normalizedTo.contains(n) || normalizedCC.contains(n)
        }) {
            return normalize(direct)
        }
        if let domainMatch = identities.first(where: { identity in
            let domain = normalize(identity).split(separator: "@").last
            return all.contains { $0.split(separator: "@").last == domain && domain != nil }
        }) {
            return normalize(domainMatch)
        }
        return identities.first.map(normalize)
    }

    private static func recipients(from list: [String]) -> [String] {
        list.map(normalize).filter { !$0.isEmpty }
    }

    private static func normalize(_ address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        // Prefer the addr-spec inside angle brackets ("Name <addr@host>").
        if let start = trimmed.lastIndex(of: "<"), let end = trimmed.firstIndex(of: ">"), start < end {
            let inner = trimmed[trimmed.index(after: start)..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty { return inner.lowercased() }
        }
        return trimmed.lowercased()
    }
}

/// Template variable rendering (CMP-06): `{{variable}}` placeholders in
/// subject and body templates.
public enum TemplateRenderer {
    /// Known variables; unknown placeholders render as the empty string so a
    /// typo'd variable never leaks into outgoing mail.
    public static let supportedVariables = ["date", "time", "recipient", "sender", "subject"]

    public static func render(
        _ template: String,
        variables: [String: String]
    ) -> String {
        var out = template
        for key in supportedVariables {
            out = out.replacingOccurrences(of: "{{\(key)}}", with: variables[key] ?? "")
        }
        // Blank any remaining (unknown) placeholders so a typo'd variable
        // never leaks into outgoing mail.
        guard out.contains("{{") else { return out }
        return out.replacingOccurrences(of: "\\{\\{[^}]*\\}\\}", with: "", options: .regularExpression)
    }

    /// Placeholders present in a template that variables did not fill — used
    /// by the template picker to warn before insert.
    public static func unfilledVariables(in template: String, variables: [String: String]) -> [String] {
        supportedVariables.filter { key in
            template.contains("{{\(key)}}") && (variables[key]?.isEmpty ?? true)
        }
    }
}

/// Provider-side search dedupe (SRC-02/07): merge remote hits into local
/// results, keeping local rows (they carry hydrated bodies) and dropping
/// remote duplicates by internet message id or app-layer id.
public enum SearchMerger {
    public struct RemoteHit: Equatable, Sendable {
        public var accountID: String
        public var internetMessageID: String?
        public var subject: String
        public var sender: String
        public var received: Date?
        public var snippet: String

        public init(
            accountID: String,
            internetMessageID: String? = nil,
            subject: String,
            sender: String,
            received: Date? = nil,
            snippet: String = ""
        ) {
            self.accountID = accountID
            self.internetMessageID = internetMessageID
            self.subject = subject
            self.sender = sender
            self.received = received
            self.snippet = snippet
        }
    }

    public struct Merged: Equatable, Sendable {
        public var local: [String]
        /// Remote-only hits, deduped and newest first.
        public var remoteOnly: [RemoteHit]
        public var coverageLabel: String
    }

    public static func merge(localIDs: [String], localInternetMessageIDs: [String?], remote: [RemoteHit], limit: Int = 100) -> Merged {
        let localKeys = Set(localIDs)
        let localMessageIDs = Set(localInternetMessageIDs.compactMap { $0.map(normalizeMessageID) })
        var seen = Set<String>()
        var remoteOnly: [RemoteHit] = []
        for hit in remote.sorted(by: { ($0.received ?? .distantPast) > ($1.received ?? .distantPast) }) {
            if let mid = hit.internetMessageID, localMessageIDs.contains(normalizeMessageID(mid)) { continue }
            let key = hit.accountID + "|" + hit.subject.lowercased() + "|" + hit.sender.lowercased()
            if localKeys.contains(key) { continue }
            guard seen.insert(key).inserted else { continue }
            remoteOnly.append(hit)
        }
        return Merged(
            local: localIDs,
            remoteOnly: Array(remoteOnly.prefix(limit)),
            coverageLabel: remoteOnly.isEmpty ? "Local" : "Local + server"
        )
    }

    private static func normalizeMessageID(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet(charactersIn: "<> ")).lowercased()
    }
}

/// Group-by-date headers for the message list (INB-09).
public enum DateGrouper {
    public enum Bucket: String, CaseIterable, Sendable {
        case today, yesterday, thisWeek, thisMonth, older
    }

    /// Returns the bucket key for a date relative to `now` (calendar-safe:
    /// uses start-of-day comparisons, not 24h arithmetic).
    public static func bucket(for date: Date, now: Date = .now, calendar: Calendar = .current) -> Bucket {
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        if day == today { return .today }
        if day == calendar.date(byAdding: .day, value: -1, to: today) { return .yesterday }
        if let weekStart = calendar.date(byAdding: .day, value: -6, to: today), day >= weekStart { return .thisWeek }
        if calendar.isDate(day, equalTo: today, toGranularity: .month) { return .thisMonth }
        return .older
    }

    public static func group(_ items: [(date: Date, id: String)], now: Date = .now, calendar: Calendar = .current) -> [(bucket: Bucket, ids: [String])] {
        var grouped: [Bucket: [String]] = [:]
        for item in items {
            grouped[bucket(for: item.date, now: now, calendar: calendar), default: []].append(item.id)
        }
        return Bucket.allCases.compactMap { bucket in
            grouped[bucket].map { (bucket, $0) }
        }
    }
}

/// Bulk action reporting (INB-10): per-item outcomes so the UI can show
/// exactly which rows failed and why, instead of one opaque error.
public enum BulkApply {
    public struct Failure: Equatable, Sendable {
        public var id: String
        public var reason: String

        public init(id: String, reason: String) {
            self.id = id
            self.reason = reason
        }
    }

    public struct Outcome: Equatable, Sendable {
        public var applied: [String]
        public var failures: [Failure]

        public var succeeded: Bool { failures.isEmpty }
        public var summary: String {
            if failures.isEmpty { return "Applied to \(applied.count) message\(applied.count == 1 ? "" : "s")" }
            return "\(applied.count) applied, \(failures.count) failed"
        }
    }

    /// Runs `action` per message id, collecting per-item failures instead of
    /// aborting on the first throw.
    public static func apply(_ ids: [String], action: (String) throws -> Void) -> Outcome {
        var applied: [String] = []
        var failures: [Failure] = []
        for id in ids {
            do {
                try action(id)
                applied.append(id)
            } catch {
                failures.append(Failure(id: id, reason: error.localizedDescription))
            }
        }
        return Outcome(applied: applied, failures: failures)
    }
}
