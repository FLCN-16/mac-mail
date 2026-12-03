import Foundation

/// Which assistant backend serves the AI affordances (AI-06, R2).
///
/// Apple on-device is the default and sends nothing off the Mac. The other
/// kinds run a remote (or user-hosted local) model; anything that leaves the
/// device is gated behind explicit consent (AI-10).
public enum AIProviderKind: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Apple Intelligence / Foundation Models, on this Mac.
    case appleOnDevice
    /// Any OpenAI-compatible `/chat/completions` endpoint: OpenAI, OpenRouter,
    /// or a locally hosted server (Ollama, LM Studio).
    case openAICompatible
    /// Anthropic's Messages API.
    case anthropic

    public var id: Self { self }

    public var title: String {
        switch self {
        case .appleOnDevice: "Apple (on-device)"
        case .openAICompatible: "OpenAI-compatible"
        case .anthropic: "Anthropic Claude"
        }
    }

    public var summary: String {
        switch self {
        case .appleOnDevice:
            "Uses Apple Intelligence on this Mac. Message content never leaves the device."
        case .openAICompatible:
            "Works with OpenAI, OpenRouter, or a local server such as Ollama or LM Studio."
        case .anthropic:
            "Sends message content to Anthropic's Claude API."
        }
    }

    /// Base URL used when the user has not overridden it. Apple needs none.
    public var defaultBaseURL: String? {
        switch self {
        case .appleOnDevice: nil
        case .openAICompatible: "https://api.openai.com/v1"
        case .anthropic: "https://api.anthropic.com"
        }
    }
}

/// Pure configuration and consent rules for the assistant (R2). The app
/// target owns the network clients and the Keychain; everything decided here
/// is unit-tested.
public enum AIAssistantConfig {

    /// True when the endpoint points at this machine (Ollama, LM Studio, …).
    /// Local endpoints need no API key and no consent — nothing leaves the Mac.
    public static func isLocalEndpoint(_ baseURL: String) -> Bool {
        guard let url = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host?.lowercased(), !host.isEmpty else { return false }
        return host == "localhost" || host == "::1" || host == "[::1]" || host.hasPrefix("127.")
    }

    /// Keychain key holding the API key for a provider. Apple needs none.
    public static func keychainKey(for provider: AIProviderKind) -> String? {
        switch provider {
        case .appleOnDevice: nil
        case .openAICompatible: "ai.apiKey.openai-compatible"
        case .anthropic: "ai.apiKey.anthropic"
        }
    }

    /// Saves a trimmed API key, or removes the entry when the value is empty.
    public static func storeAPIKey(_ value: String, for provider: AIProviderKind, in store: any AISecretStore) {
        guard let key = keychainKey(for: provider) else { return }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            store.removeSecret(forKey: key)
        } else {
            store.setSecret(trimmed, forKey: key)
        }
    }

    /// Decision procedure shared by the settings pane and the assistant
    /// provider: nil means the configuration may run.
    public static func validate(_ settings: AIAssistantSettings, hasAPIKey: Bool) -> AIAssistantIssue? {
        switch settings.provider {
        case .appleOnDevice:
            return nil
        case .openAICompatible, .anthropic:
            guard settings.effectiveBaseURL != nil else { return .missingBaseURL }
            if settings.isCloud {
                guard settings.isConsented else { return .consentRequired }
                guard hasAPIKey else { return .missingAPIKey }
            }
            guard !settings.trimmedModelID.isEmpty else { return .missingModel }
            return nil
        }
    }
}

/// User-editable assistant configuration. Persisted as JSON in the
/// `app_preferences` table under the `app.assistant` key.
public struct AIAssistantSettings: Codable, Equatable, Sendable {
    public var provider: AIProviderKind
    public var modelID: String
    /// Base-URL override for OpenAI-compatible endpoints (OpenRouter, Ollama,
    /// LM Studio) and Anthropic proxies. Empty means the provider default.
    public var baseURL: String
    /// Consent bookkeeping (AI-10): which provider the user accepted the
    /// disclosure for, and when. Reset whenever consent is revoked.
    public var consentAcceptedAt: Date?
    public var consentProvider: AIProviderKind?

    public init(
        provider: AIProviderKind = .appleOnDevice,
        modelID: String = "",
        baseURL: String = "",
        consentAcceptedAt: Date? = nil,
        consentProvider: AIProviderKind? = nil
    ) {
        self.provider = provider
        self.modelID = modelID
        self.baseURL = baseURL
        self.consentAcceptedAt = consentAcceptedAt
        self.consentProvider = consentProvider
    }

    /// Base URL that requests will actually use, with the provider default
    /// filled in. Nil for the on-device provider.
    public var effectiveBaseURL: String? {
        guard provider != .appleOnDevice else { return nil }
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? provider.defaultBaseURL : trimmed
    }

    /// Whether the selected configuration sends mailbox content off this Mac.
    public var isCloud: Bool {
        switch provider {
        case .appleOnDevice:
            false
        case .anthropic:
            true
        case .openAICompatible:
            !AIAssistantConfig.isLocalEndpoint(effectiveBaseURL ?? "")
        }
    }

    /// A cloud provider may act only after the user accepted its disclosure
    /// (AI-10). On-device and local endpoints are always allowed.
    public var isConsented: Bool {
        guard isCloud else { return true }
        return consentProvider == provider && consentAcceptedAt != nil
    }

    public mutating func acceptConsent(now: Date = .now) {
        consentProvider = provider
        consentAcceptedAt = now
    }

    public mutating func revokeConsent() {
        consentProvider = nil
        consentAcceptedAt = nil
    }

    /// "Who is answering" label shown wherever the assistant acts (AI-10).
    public var disclosure: String {
        switch provider {
        case .appleOnDevice:
            return "Apple (on-device)"
        case .anthropic, .openAICompatible:
            let model = trimmedModelID
            let host = effectiveBaseURL.flatMap { URL(string: $0)?.host } ?? ""
            let where_ = isCloud ? host : "local"
            return model.isEmpty ? "\(provider.title) (\(where_))" : "\(provider.title) · \(model) (\(where_))"
        }
    }

    /// Model ID with surrounding whitespace removed; safe to use as the
    /// request's model field and in the assistant disclosure.
    public var trimmedModelID: String {
        modelID.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum AIAssistantIssue: Equatable, Sendable {
    case missingBaseURL
    case consentRequired
    case missingAPIKey
    case missingModel

    public var message: String {
        switch self {
        case .missingBaseURL:
            "Enter a server address for this AI provider in Settings → AI."
        case .consentRequired:
            "Allow MacMail to send message content to this provider in Settings → AI, or switch back to Apple (on-device)."
        case .missingAPIKey:
            "Add an API key for this AI provider in Settings → AI, or switch back to Apple (on-device)."
        case .missingModel:
            "Choose a model for this AI provider in Settings → AI."
        }
    }
}

/// Where API keys live. The app target implements this over the Keychain;
/// tests and previews use the in-memory store.
public protocol AISecretStore: Sendable {
    func secret(forKey key: String) -> String?
    func setSecret(_ value: String, forKey key: String)
    func removeSecret(forKey key: String)
}

/// Thread-safe in-memory store for tests, previews, and model-less runs.
public final class InMemoryAISecretStore: AISecretStore, @unchecked Sendable {
    private var storage: [String: String] = [:]
    private let lock = NSLock()

    public init() {}

    public func secret(forKey key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    public func setSecret(_ value: String, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        storage[key] = value
    }

    public func removeSecret(forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: key)
    }
}
