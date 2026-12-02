import Foundation

/// UI-free on-device mail intelligence surface (AI-*, RD-09).
///
/// Every AI affordance in the app consumes this protocol, never
/// `FoundationModels` directly, so each one is disabled-safe without a
/// model: implementations report availability up front and throw
/// `MailAssistantError.unavailable` if used while unavailable. No mailbox
/// content leaves the device — implementers are restricted to on-device
/// models by contract.
public protocol MailAssistant: Sendable {
    /// Whether the on-device model can serve requests right now.
    var isAvailable: Bool { get }
    /// Human-readable reason shown when `isAvailable` is false.
    var unavailableReason: String? { get }

    func summarize(thread: AssistantThreadContext) async throws -> String
    func rewrite(_ text: String, instruction: String) async throws -> String
    func translate(_ text: String, to targetLanguage: String) async throws -> String
    /// Suggest a smart-tab category for the thread ("primary", "updates",
    /// "promotions", or a custom tab name).
    func suggestTriage(thread: AssistantThreadContext) async throws -> TriageSuggestion
    /// Suggest concrete follow-up actions (reply, archive, flag, …) for the
    /// thread; empty when nothing worth doing.
    func suggestThreadActions(thread: AssistantThreadContext) async throws -> [ThreadActionSuggestion]
    /// Draft a reply body for the received text.
    func draftReply(to received: String, instruction: String?) async throws -> String
}

public enum MailAssistantError: LocalizedError, Equatable, Sendable {
    case unavailable(String)
    case malformedResponse(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let reason): return reason
        case .malformedResponse(let detail): return "The model response could not be used: \(detail)"
        }
    }
}

/// The minimal thread snapshot the assistant needs. Built from the viewer's
/// `EmailThread` at the call site so MailCore stays UI-free.
public struct AssistantThreadContext: Sendable {
    public var subject: String
    public var participants: [String]
    /// Plain-text bodies, one entry per message, newest last.
    public var messageTexts: [String]

    public init(subject: String, participants: [String], messageTexts: [String]) {
        self.subject = subject
        self.participants = participants
        self.messageTexts = messageTexts
    }

    /// The compact transcript handed to the model, bounded to keep prompts
    /// deterministic in size.
    public var plainText: String {
        let body = messageTexts.joined(separator: "\n\n").prefix(4000)
        return "Subject: \(subject)\nParticipants: \(participants.joined(separator: ", "))\n\n\(body)"
    }
}

public struct TriageSuggestion: Equatable, Sendable {
    public var category: String
    public var rationale: String
    public var confidence: Double

    public init(category: String, rationale: String, confidence: Double = 0.5) {
        self.category = category
        self.rationale = rationale
        self.confidence = confidence
    }
}

public struct ThreadActionSuggestion: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable, CaseIterable {
        case reply, archive, flag, snooze, unsubscribe, draftCommitment
    }

    public var id: String { "\(kind.rawValue):\(rationale)" }
    public var kind: Kind
    public var rationale: String

    public init(kind: Kind, rationale: String) {
        self.kind = kind
        self.rationale = rationale
    }
}

/// Lenient parsers for structured model responses, split out of the app
/// target so they are unit-testable without FoundationModels.
public enum AssistantResponseParser {

    /// Expects "category :: rationale" (or ": "); returns nil on garbage.
    public static func triage(_ response: String) -> TriageSuggestion? {
        let parts = response
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let category = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
        let rationale = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: ": \t"))
        guard !category.isEmpty, category.count <= 32 else { return nil }
        return TriageSuggestion(category: category, rationale: rationale.isEmpty ? category : rationale)
    }

    /// One action per line, "kind :: rationale". Unknown kinds are skipped so
    /// a chatty model cannot inject unsupported affordances.
    public static func threadActions(_ response: String) -> [ThreadActionSuggestion] {
        response
            .split(separator: "\n")
            .compactMap { line -> ThreadActionSuggestion? in
                let parts = line.split(separator: ":", maxSplits: 1)
                guard parts.count == 2 else { return nil }
                let rawKind = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
                guard let kind = ThreadActionSuggestion.Kind(rawValue: rawKind) else { return nil }
                let rationale = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: ": \t"))
                return ThreadActionSuggestion(kind: kind, rationale: rationale.isEmpty ? kind.rawValue : rationale)
            }
    }
}

/// Deterministic fake for tests, previews, and model-less environments.
/// Records every call so tests can assert affordances were (or were not)
/// exercised.
public final class ScriptedMailAssistant: MailAssistant, @unchecked Sendable {
    public private(set) var callCounts: [String: Int] = [:]

    private let available: Bool
    private let reason: String?
    private let lock = NSLock()
    private let summary: String
    private let rewritten: String
    private let translated: String
    private let triage: TriageSuggestion
    private let actions: [ThreadActionSuggestion]
    private let reply: String

    public init(
        available: Bool = true,
        unavailableReason: String? = "On-device Apple Intelligence is unavailable on this Mac.",
        summary: String = "Scripted summary.",
        rewritten: String = "Scripted rewrite.",
        translated: String = "Scripted translation.",
        triage: TriageSuggestion = TriageSuggestion(category: "updates", rationale: "Scripted"),
        actions: [ThreadActionSuggestion] = [],
        reply: String = "Scripted reply."
    ) {
        self.available = available
        self.reason = available ? nil : unavailableReason
        self.summary = summary
        self.rewritten = rewritten
        self.translated = translated
        self.triage = triage
        self.actions = actions
        self.reply = reply
    }

    public var isAvailable: Bool { available }
    public var unavailableReason: String? { reason }

    public func summarize(thread: AssistantThreadContext) async throws -> String {
        record("summarize")
        try guardAvailable()
        return summary
    }

    public func rewrite(_ text: String, instruction: String) async throws -> String {
        record("rewrite")
        try guardAvailable()
        return rewritten
    }

    public func translate(_ text: String, to targetLanguage: String) async throws -> String {
        record("translate")
        try guardAvailable()
        return translated
    }

    public func suggestTriage(thread: AssistantThreadContext) async throws -> TriageSuggestion {
        record("suggestTriage")
        try guardAvailable()
        return triage
    }

    public func suggestThreadActions(thread: AssistantThreadContext) async throws -> [ThreadActionSuggestion] {
        record("suggestThreadActions")
        try guardAvailable()
        return actions
    }

    public func draftReply(to received: String, instruction: String?) async throws -> String {
        record("draftReply")
        try guardAvailable()
        return reply
    }

    private func record(_ name: String) {
        lock.lock()
        defer { lock.unlock() }
        callCounts[name, default: 0] += 1
    }

    private func guardAvailable() throws {
        guard available else {
            throw MailAssistantError.unavailable(unavailableReason ?? "The on-device model is unavailable.")
        }
    }
}

/// Prompt text shared by the Foundation Models implementation and previews,
/// kept next to the protocol so affordances stay consistent.
public enum MailAssistantPrompts {
    public static let summary = """
    Summarize this email conversation in 2 concise sentences highlighting \
    key requests, dates, or decisions.
    """
    public static let rewrite = """
    Edit email text according to the requested operation. Return only the \
    resulting email body.
    """
    public static let translate = """
    Translate the email text into the requested language. Return only the \
    translated text.
    """
    public static let triage = """
    Suggest one inbox category for this email. Reply with exactly \
    "category :: reason" where category is primary, updates, or promotions.
    """
    public static let threadActions = """
    Suggest up to three concrete follow-up actions for this email thread. \
    One per line, exactly "kind :: reason" where kind is one of: reply, \
    archive, flag, snooze, unsubscribe, draftCommitment.
    """
    public static let draftReply = """
    Draft a concise email reply following the writer's request. Use the \
    received email as context only. Return just the reply body.
    """
}
