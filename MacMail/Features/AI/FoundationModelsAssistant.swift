import FoundationModels
import MailCore
import Observation

/// `MailAssistant` backed by Apple's on-device Foundation Models (AI-*).
/// Mailbox content never leaves the device: every request goes to
/// `LanguageModelSession`, which is on-device by definition.
struct FoundationModelsAssistant: MailAssistant {
    var isAvailable: Bool {
        SystemLanguageModel.default.availability == .available
    }

    var unavailableReason: String? {
        isAvailable
            ? nil
            : "On-device Apple Intelligence is unavailable on this Mac."
    }

    func summarize(thread: AssistantThreadContext) async throws -> String {
        try guardAvailable()
        let session = LanguageModelSession(instructions: MailAssistantPrompts.summary)
        let result = try await session.respond(to: thread.plainText)
        return result.content
    }

    func rewrite(_ text: String, instruction: String) async throws -> String {
        try guardAvailable()
        let session = LanguageModelSession(instructions: MailAssistantPrompts.rewrite)
        let prompt = "Operation: \(instruction)\n\nEmail text:\n\(text)"
        let result = try await session.respond(to: prompt)
        return result.content
    }

    func translate(_ text: String, to targetLanguage: String) async throws -> String {
        try guardAvailable()
        let session = LanguageModelSession(instructions: MailAssistantPrompts.translate)
        let prompt = "Target language: \(targetLanguage)\n\nText:\n\(text)"
        let result = try await session.respond(to: prompt)
        return result.content
    }

    func suggestTriage(thread: AssistantThreadContext) async throws -> TriageSuggestion {
        try guardAvailable()
        let session = LanguageModelSession(instructions: MailAssistantPrompts.triage)
        let result = try await session.respond(to: thread.plainText)
        guard let suggestion = AssistantResponseParser.triage(result.content) else {
            throw MailAssistantError.malformedResponse("expected “category :: reason”, got “\(result.content.prefix(80))”")
        }
        return suggestion
    }

    func suggestThreadActions(thread: AssistantThreadContext) async throws -> [ThreadActionSuggestion] {
        try guardAvailable()
        let session = LanguageModelSession(instructions: MailAssistantPrompts.threadActions)
        let result = try await session.respond(to: thread.plainText)
        let actions = AssistantResponseParser.threadActions(result.content)
        if actions.isEmpty && !result.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw MailAssistantError.malformedResponse("no usable action lines in “\(result.content.prefix(80))”")
        }
        return actions
    }

    func draftReply(to received: String, instruction: String?) async throws -> String {
        try guardAvailable()
        let session = LanguageModelSession(instructions: MailAssistantPrompts.draftReply)
        // `received` is the caller's full context block (quoted email, current
        // draft); pass it through verbatim and append the writer's request.
        var prompt = received
        if let instruction, !instruction.isEmpty {
            prompt += "\nWriter’s request: \(instruction)"
        }
        let result = try await session.respond(to: prompt)
        return result.content
    }

    private func guardAvailable() throws {
        guard isAvailable else {
            throw MailAssistantError.unavailable(unavailableReason ?? "The on-device model is unavailable.")
        }
    }
}

/// Observable environment holder so SwiftUI views consume a `MailAssistant`
/// without knowing the implementation. The fake can be swapped in for
/// previews and tests.
@MainActor
@Observable
final class AssistantProvider {
    let assistant: any MailAssistant

    init(assistant: any MailAssistant = FoundationModelsAssistant()) {
        self.assistant = assistant
    }
}
