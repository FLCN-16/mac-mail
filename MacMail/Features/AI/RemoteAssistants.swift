import Foundation
import MailCore

/// Shared HTTP plumbing for remote assistants (R2): one JSON POST, one
/// string answer. No streaming — every `MailAssistant` affordance is a
/// single round trip, matching the on-device implementation's shape.
enum RemoteAssistantHTTP {
    static func postJSON(url: URL, headers: [String: String], body: [String: Any]) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MailAssistantError.malformedResponse("no HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw MailAssistantError.unavailable(
                "The AI provider returned HTTP \(http.statusCode): \(body.prefix(200))")
        }
        return data
    }
}

/// `MailAssistant` over any OpenAI-compatible `/chat/completions` endpoint —
/// OpenAI, OpenRouter, or a local server such as Ollama or LM Studio (AI-06).
struct OpenAICompatibleAssistant: MailAssistant {
    let baseURL: String
    let apiKey: String?
    let model: String

    var isAvailable: Bool { !model.isEmpty && effectiveURL != nil }

    var unavailableReason: String? {
        if effectiveURL == nil { return "This OpenAI-compatible endpoint address is invalid. Fix it in Settings → AI." }
        if model.isEmpty { return AIAssistantIssue.missingModel.message }
        return nil
    }

    private var effectiveURL: URL? {
        URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?
            .appendingPathComponent("chat/completions")
    }

    func summarize(thread: AssistantThreadContext) async throws -> String {
        try await complete(system: MailAssistantPrompts.summary, user: thread.plainText)
    }

    func rewrite(_ text: String, instruction: String) async throws -> String {
        try await complete(system: MailAssistantPrompts.rewrite, user: "Operation: \(instruction)\n\nEmail text:\n\(text)")
    }

    func translate(_ text: String, to targetLanguage: String) async throws -> String {
        try await complete(system: MailAssistantPrompts.translate, user: "Target language: \(targetLanguage)\n\nText:\n\(text)")
    }

    func suggestTriage(thread: AssistantThreadContext) async throws -> TriageSuggestion {
        let content = try await complete(system: MailAssistantPrompts.triage, user: thread.plainText)
        guard let suggestion = AssistantResponseParser.triage(content) else {
            throw MailAssistantError.malformedResponse("expected “category :: reason”, got “\(content.prefix(80))”")
        }
        return suggestion
    }

    func suggestThreadActions(thread: AssistantThreadContext) async throws -> [ThreadActionSuggestion] {
        let content = try await complete(system: MailAssistantPrompts.threadActions, user: thread.plainText)
        let actions = AssistantResponseParser.threadActions(content)
        if actions.isEmpty && content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw MailAssistantError.malformedResponse("empty response")
        }
        return actions
    }

    func draftReply(to received: String, instruction: String?) async throws -> String {
        var prompt = received
        if let instruction, !instruction.isEmpty {
            prompt += "\nWriter’s request: \(instruction)"
        }
        return try await complete(system: MailAssistantPrompts.draftReply, user: prompt)
    }

    private func complete(system: String, user: String) async throws -> String {
        guard let url = effectiveURL else {
            throw MailAssistantError.unavailable(unavailableReason ?? "Invalid endpoint.")
        }
        let messages: [[String: String]] = [["role": "system", "content": system],
                                            ["role": "user", "content": user]]
        let body: [String: Any] = ["model": model, "messages": messages]
        // Local servers (Ollama, LM Studio) run without a key; only send
        // auth when one is set.
        var headers = ["Content-Type": "application/json"]
        if let apiKey, !apiKey.isEmpty {
            headers["Authorization"] = "Bearer " + apiKey
        }
        let data = try await RemoteAssistantHTTP.postJSON(url: url, headers: headers, body: body)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        guard let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw MailAssistantError.malformedResponse("no message content in the response")
        }
        return content
    }
}

/// `MailAssistant` over Anthropic's Messages API (AI-06).
struct AnthropicAssistant: MailAssistant {
    static let version = "2023-06-01"
    let baseURL: String
    let apiKey: String
    let model: String

    var isAvailable: Bool { !model.isEmpty && effectiveURL != nil }

    var unavailableReason: String? {
        if effectiveURL == nil { return "This Anthropic endpoint address is invalid. Fix it in Settings → AI." }
        if model.isEmpty { return AIAssistantIssue.missingModel.message }
        return nil
    }

    private var effectiveURL: URL? {
        URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?
            .appendingPathComponent("v1/messages")
    }

    func summarize(thread: AssistantThreadContext) async throws -> String {
        try await complete(system: MailAssistantPrompts.summary, user: thread.plainText)
    }

    func rewrite(_ text: String, instruction: String) async throws -> String {
        try await complete(system: MailAssistantPrompts.rewrite, user: "Operation: \(instruction)\n\nEmail text:\n\(text)")
    }

    func translate(_ text: String, to targetLanguage: String) async throws -> String {
        try await complete(system: MailAssistantPrompts.translate, user: "Target language: \(targetLanguage)\n\nText:\n\(text)")
    }

    func suggestTriage(thread: AssistantThreadContext) async throws -> TriageSuggestion {
        let content = try await complete(system: MailAssistantPrompts.triage, user: thread.plainText)
        guard let suggestion = AssistantResponseParser.triage(content) else {
            throw MailAssistantError.malformedResponse("expected “category :: reason”, got “\(content.prefix(80))”")
        }
        return suggestion
    }

    func suggestThreadActions(thread: AssistantThreadContext) async throws -> [ThreadActionSuggestion] {
        let content = try await complete(system: MailAssistantPrompts.threadActions, user: thread.plainText)
        let actions = AssistantResponseParser.threadActions(content)
        if actions.isEmpty && content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw MailAssistantError.malformedResponse("empty response")
        }
        return actions
    }

    func draftReply(to received: String, instruction: String?) async throws -> String {
        var prompt = received
        if let instruction, !instruction.isEmpty {
            prompt += "\nWriter’s request: \(instruction)"
        }
        return try await complete(system: MailAssistantPrompts.draftReply, user: prompt)
    }

    private func complete(system: String, user: String) async throws -> String {
        guard let url = effectiveURL else {
            throw MailAssistantError.unavailable(unavailableReason ?? "Invalid endpoint.")
        }
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 1024,
            "system": system,
            "messages": [["role": "user", "content": user]],
        ]
        let data = try await RemoteAssistantHTTP.postJSON(
            url: url,
            headers: [
                "Content-Type": "application/json",
                "x-api-key": apiKey,
                "anthropic-version": Self.version,
            ],
            body: body)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        guard let blocks = json["content"] as? [[String: Any]] else {
            throw MailAssistantError.malformedResponse("no content blocks in the response")
        }
        let text = blocks.compactMap { $0["text"] as? String }.joined()
        guard !text.isEmpty else {
            throw MailAssistantError.malformedResponse("no text blocks in the response")
        }
        return text
    }
}
