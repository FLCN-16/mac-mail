import Foundation
import MailCore

/// Pure rules evaluator (RUL-01–07).
///
/// A rule's persisted `conditionTreeJSON` / `actionsJSON` columns hold the
/// Codable trees below. Evaluation is a pure function of the rule plus a
/// message context; the caller owns persistence (verdict records provide
/// idempotence via `hasRuleExecuted`), which keeps the engine unit-testable
/// without a database.
public enum RulesEngine {

    // MARK: - Condition tree

    public struct Condition: Codable, Equatable, Sendable {
        public enum Field: String, Codable, Sendable, CaseIterable {
            case from, to, subject, body, hasAttachment, isSubscription, category
        }

        public enum Op: String, Codable, Sendable, CaseIterable {
            case contains, equals, startsWith, endsWith, matchesRegex, isTrue, isFalse
        }

        public var field: Field
        public var op: Op
        public var value: String

        public init(field: Field, op: Op, value: String = "") {
            self.field = field
            self.op = op
            self.value = value
        }
    }

    public struct ConditionGroup: Codable, Equatable, Sendable {
        public enum Mode: String, Codable, Sendable, CaseIterable {
            case all, any
        }

        public var mode: Mode
        public var conditions: [Condition]
        public var groups: [ConditionGroup]

        public init(
            mode: Mode = .all,
            conditions: [Condition] = [],
            groups: [ConditionGroup] = []
        ) {
            self.mode = mode
            self.conditions = conditions
            self.groups = groups
        }
    }

    // MARK: - Actions

    public struct Action: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable, CaseIterable {
            case markRead, flag, archive, trash, setCategory, assignTag, markForReply
        }

        public var kind: Kind
        /// Category name for `setCategory`, tag ID for `assignTag`.
        public var parameter: String?

        public init(kind: Kind, parameter: String? = nil) {
            self.kind = kind
            self.parameter = parameter
        }
    }

    // MARK: - Message context

    /// The sliver of a message a rule may see. Built from `MessageRecord`
    /// (or by hand in tests).
    public struct MessageContext: Equatable, Sendable {
        public var subject: String
        public var from: String
        public var to: [String]
        public var body: String
        public var hasAttachment: Bool
        public var isSubscription: Bool
        public var category: String

        public init(
            subject: String,
            from: String,
            to: [String] = [],
            body: String = "",
            hasAttachment: Bool = false,
            isSubscription: Bool = false,
            category: String = "primary"
        ) {
            self.subject = subject
            self.from = from
            self.to = to
            self.body = body
            self.hasAttachment = hasAttachment
            self.isSubscription = isSubscription
            self.category = category
        }

        public init(message: MessageRecord, category: String) {
            self.init(
                subject: message.subject,
                from: message.fromAddress,
                to: message.to.map(\.address),
                body: [message.snippet, message.textBody, message.htmlBodySanitized]
                    .compactMap { $0 }
                    .joined(separator: "\n"),
                hasAttachment: message.hasAttachments,
                isSubscription: message.isSubscription,
                category: category
            )
        }
    }

    // MARK: - Serialization

    public static func encode(_ group: ConditionGroup) -> String {
        (try? JSONEncoder().encode(group)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    public static func encode(_ actions: [Action]) -> String {
        (try? JSONEncoder().encode(actions)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    public static func decodeConditions(_ json: String) -> ConditionGroup {
        (try? JSONDecoder().decode(ConditionGroup.self, from: Data(json.utf8))) ?? ConditionGroup()
    }

    public static func decodeActions(_ json: String) -> [Action] {
        (try? JSONDecoder().decode([Action].self, from: Data(json.utf8))) ?? []
    }

    // MARK: - Evaluation

    public struct Evaluation: Equatable, Sendable {
        public var matched: Bool
        public var actions: [Action]
        public var errorText: String?

        public static let noMatch = Evaluation(matched: false, actions: [], errorText: nil)
    }

    public static func evaluate(rule: RuleRecord, context: MessageContext) -> Evaluation {
        guard rule.enabled else { return .noMatch }
        let tree = decodeConditions(rule.conditionTreeJSON)
        let matched = (try? matches(tree, context: context)) ?? false
        guard matched else { return .noMatch }
        return Evaluation(matched: true, actions: decodeActions(rule.actionsJSON), errorText: nil)
    }

    public static func matches(_ group: ConditionGroup, context: MessageContext) throws -> Bool {
        let conditionResults = group.conditions.map { matches($0, context: context) }
        let groupResults = try group.groups.map { try matches($0, context: context) }
        switch group.mode {
        case .all: return (conditionResults + groupResults).allSatisfy { $0 }
        case .any: return (conditionResults + groupResults).contains(true)
        }
    }

    public static func matches(_ condition: Condition, context: MessageContext) -> Bool {
        switch condition.field {
        case .hasAttachment:
            return condition.op == .isTrue ? context.hasAttachment
                : condition.op == .isFalse ? !context.hasAttachment : false
        case .isSubscription:
            return condition.op == .isTrue ? context.isSubscription
                : condition.op == .isFalse ? !context.isSubscription : false
        case .category:
            return compare(context.category, condition)
        default:
            return compare(subject(for: condition.field, context: context), condition)
        }
    }

    private static func subject(for field: Condition.Field, context: MessageContext) -> String {
        switch field {
        case .from: return context.from
        case .to: return context.to.joined(separator: ", ")
        case .subject: return context.subject
        case .body: return context.body
        default: return ""
        }
    }

    private static func compare(_ lhs: String, _ condition: Condition) -> Bool {
        let value = condition.value
        switch condition.op {
        case .contains: return lhs.localizedCaseInsensitiveContains(value)
        case .equals: return lhs.compare(value, options: .caseInsensitive) == .orderedSame
        case .startsWith: return lhs.lowercased().hasPrefix(value.lowercased())
        case .endsWith: return lhs.lowercased().hasSuffix(value.lowercased())
        case .matchesRegex:
            return lhs.range(of: value, options: .regularExpression) != nil
        case .isTrue, .isFalse: return false
        }
    }

    // MARK: - Run planning

    /// What to apply for one message, honoring rule order, account scope,
    /// enablement, `stopProcessing`, and idempotence through already-recorded
    /// verdicts. Pure over its inputs; the caller records the verdicts it
    /// returns so the same rule never executes twice on the same message for
    /// the same rule version.
    public struct Applied: Equatable, Sendable {
        public var rule: RuleRecord
        public var evaluation: Evaluation
    }

    public static func plan(
        rules: [RuleRecord],
        context: MessageContext,
        accountID: String,
        alreadyExecuted: (_ rule: RuleRecord) -> Bool
    ) -> [Applied] {
        var applied: [Applied] = []
        for rule in rules.sorted(by: { $0.sortOrder < $1.sortOrder }) {
            guard rule.enabled else { continue }
            guard rule.accountScope.contains("*") || rule.accountScope.contains(accountID) else { continue }
            guard !alreadyExecuted(rule) else { continue }

            let evaluation = evaluate(rule: rule, context: context)
            if evaluation.matched {
                applied.append(Applied(rule: rule, evaluation: evaluation))
                if rule.stopProcessing { break }
            }
        }
        return applied
    }
}
