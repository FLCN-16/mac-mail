import Foundation
import Testing

@testable import MailCore

@Suite("AI assistant configuration (R2)")
struct AIAssistantConfigTests {

    // MARK: - Provider selection

    @Test("Apple on-device is the default provider")
    func defaultProviderIsApple() {
        let settings = AIAssistantSettings()
        #expect(settings.provider == .appleOnDevice)
        #expect(!settings.isCloud)
        #expect(settings.effectiveBaseURL == nil)
    }

    @Test("Every provider kind has a title, summary, and defaults")
    func providerMetadata() {
        for kind in AIProviderKind.allCases {
            #expect(!kind.title.isEmpty)
            #expect(!kind.summary.isEmpty)
            if kind == .appleOnDevice {
                #expect(kind.defaultBaseURL == nil)
                #expect(AIAssistantConfig.keychainKey(for: kind) == nil)
            } else {
                #expect(kind.defaultBaseURL != nil)
                #expect(AIAssistantConfig.keychainKey(for: kind) != nil)
            }
        }
    }

    @Test("Codable round-trip preserves settings")
    func codableRoundTrip() throws {
        var settings = AIAssistantSettings(provider: .openAICompatible, modelID: "llama3", baseURL: "http://localhost:11434/v1")
        settings.acceptConsent(now: Date(timeIntervalSince1970: 1000))
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AIAssistantSettings.self, from: encoded)
        #expect(decoded == settings)
    }

    @Test("Legacy JSON without the consent fields decodes to defaults")
    func legacyJSONDecodes() throws {
        let json = #"{"provider":"openAICompatible","modelID":"gpt-4o","baseURL":""}"#
        let decoded = try JSONDecoder().decode(AIAssistantSettings.self, from: Data(json.utf8))
        #expect(decoded.provider == .openAICompatible)
        #expect(decoded.consentAcceptedAt == nil)
        #expect(decoded.consentProvider == nil)
    }

    // MARK: - Local vs cloud endpoints

    @Test("Local endpoint detection covers loopback hosts")
    func localEndpointDetection() {
        #expect(AIAssistantConfig.isLocalEndpoint("http://localhost:11434/v1"))
        #expect(AIAssistantConfig.isLocalEndpoint("http://127.0.0.1:1234/v1"))
        #expect(AIAssistantConfig.isLocalEndpoint("http://127.9.9.9:1234"))
        #expect(AIAssistantConfig.isLocalEndpoint("  http://localhost:1234  "))
        #expect(!AIAssistantConfig.isLocalEndpoint("https://api.openai.com/v1"))
        #expect(!AIAssistantConfig.isLocalEndpoint("https://openrouter.ai/api/v1"))
        #expect(!AIAssistantConfig.isLocalEndpoint(""))
        #expect(!AIAssistantConfig.isLocalEndpoint("not a url"))
    }

    @Test("OpenAI-compatible endpoints fall back to the provider default base URL")
    func effectiveBaseURLFallback() {
        var settings = AIAssistantSettings(provider: .openAICompatible)
        #expect(settings.effectiveBaseURL == "https://api.openai.com/v1")
        #expect(settings.isCloud)

        settings.baseURL = "http://localhost:11434/v1"
        #expect(settings.effectiveBaseURL == "http://localhost:11434/v1")
        #expect(!settings.isCloud)
    }

    // MARK: - Consent gating (AI-10)

    @Test("Cloud providers require consent before they may act")
    func cloudRequiresConsent() {
        var settings = AIAssistantSettings(provider: .anthropic, modelID: "claude-sonnet-4-5")
        #expect(settings.isCloud)
        #expect(!settings.isConsented)

        settings.acceptConsent(now: Date(timeIntervalSince1970: 5000))
        #expect(settings.isConsented)
        #expect(settings.consentProvider == .anthropic)

        // Switching providers invalidates the old consent.
        settings.provider = .openAICompatible
        #expect(!settings.isConsented)

        settings.revokeConsent()
        #expect(settings.consentAcceptedAt == nil)
        #expect(settings.consentProvider == nil)
    }

    @Test("Local and on-device providers never require consent")
    func localNeedsNoConsent() {
        var settings = AIAssistantSettings(provider: .openAICompatible, baseURL: "http://localhost:11434/v1")
        #expect(settings.isConsented)
        settings.provider = .appleOnDevice
        #expect(settings.isConsented)
    }

    @Test("Consent accepted for one cloud provider does not carry to another")
    func consentIsPerProvider() {
        var settings = AIAssistantSettings(provider: .anthropic, modelID: "claude-sonnet-4-5")
        settings.acceptConsent()
        settings.provider = .openAICompatible
        #expect(!settings.isConsented)
    }

    // MARK: - Validation

    @Test("Apple on-device always validates")
    func appleAlwaysValid() {
        #expect(AIAssistantConfig.validate(AIAssistantSettings(), hasAPIKey: false) == nil)
    }

    @Test("A local OpenAI-compatible endpoint needs no key or consent, only a model")
    func localValidation() {
        var settings = AIAssistantSettings(provider: .openAICompatible, baseURL: "http://localhost:11434/v1")
        #expect(AIAssistantConfig.validate(settings, hasAPIKey: false) == .missingModel)
        settings.modelID = "llama3"
        #expect(AIAssistantConfig.validate(settings, hasAPIKey: false) == nil)
    }

    @Test("A cloud provider is blocked until consented, keyed, and named")
    func cloudValidationOrder() {
        var settings = AIAssistantSettings(provider: .anthropic)
        #expect(AIAssistantConfig.validate(settings, hasAPIKey: false) == .consentRequired)

        settings.acceptConsent()
        #expect(AIAssistantConfig.validate(settings, hasAPIKey: false) == .missingAPIKey)

        #expect(AIAssistantConfig.validate(settings, hasAPIKey: true) == .missingModel)
        settings.modelID = "claude-sonnet-4-5"
        #expect(AIAssistantConfig.validate(settings, hasAPIKey: true) == nil)
    }

    @Test("Issue messages are actionable")
    func issueMessages() {
        for issue in [AIAssistantIssue.missingBaseURL, .consentRequired, .missingAPIKey, .missingModel] {
            #expect(!issue.message.isEmpty)
        }
    }

    // MARK: - Key storage

    @Test("In-memory secret store round-trips and removes keys")
    func secretStoreRoundTrip() {
        let store = InMemoryAISecretStore()
        #expect(store.secret(forKey: "k") == nil)

        store.setSecret("abc", forKey: "k")
        #expect(store.secret(forKey: "k") == "abc")

        store.setSecret("def", forKey: "k")
        #expect(store.secret(forKey: "k") == "def")

        store.removeSecret(forKey: "k")
        #expect(store.secret(forKey: "k") == nil)
    }

    @Test("API keys are trimmed and empty values remove the entry")
    func apiKeySaveRules() {
        let store = InMemoryAISecretStore()
        let anthropic = AIAssistantConfig.keychainKey(for: .anthropic)!

        AIAssistantConfig.storeAPIKey("  sk-ant-123  ", for: .anthropic, in: store)
        #expect(store.secret(forKey: anthropic) == "sk-ant-123")

        AIAssistantConfig.storeAPIKey("   ", for: .anthropic, in: store)
        #expect(store.secret(forKey: anthropic) == nil)
    }

    @Test("Apple on-device never stores a key")
    func appleStoresNoKey() {
        let store = InMemoryAISecretStore()
        AIAssistantConfig.storeAPIKey("whatever", for: .appleOnDevice, in: store)
        #expect(store.secret(forKey: "ai.apiKey.appleOnDevice") == nil)
    }
}
