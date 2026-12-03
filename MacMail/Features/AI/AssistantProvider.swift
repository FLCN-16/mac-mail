import Foundation
import MailCore
import MailStorage
import Observation
import Security

/// Keychain-backed API-key storage for remote assistants (AI-06). Separate
/// service namespace from account credentials; values are device-only.
struct AIKeychainSecretStore: AISecretStore {
    static let service = "com.example.macmail.ai"

    func secret(forKey key: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                     kSecAttrService as String: Self.service,
                                     kSecAttrAccount as String: key,
                                     kSecReturnData as String: true,
                                     kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let value = String(data: data, encoding: .utf8) else { return nil }
        return value
    }

    func setSecret(_ value: String, forKey key: String) {
        let data = Data(value.utf8)
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: Self.service,
                                   kSecAttrAccount as String: key]
        let updated = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard updated != errSecSuccess else { return }
        var item = base
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    func removeSecret(forKey key: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrService as String: Self.service,
                       kSecAttrAccount as String: key] as CFDictionary)
    }
}

/// Placeholder used when a remote provider is selected but not usable yet
/// (no consent, no API key, no model). The reason tells the user exactly
/// where to finish setup — recoverable by finishing setup or switching
/// back to the on-device provider (AI-10).
struct UnavailableAssistant: MailAssistant {
    let reason: String

    var isAvailable: Bool { false }
    var unavailableReason: String? { reason }

    func summarize(thread: AssistantThreadContext) async throws -> String { throw MailAssistantError.unavailable(reason) }
    func rewrite(_ text: String, instruction: String) async throws -> String { throw MailAssistantError.unavailable(reason) }
    func translate(_ text: String, to targetLanguage: String) async throws -> String { throw MailAssistantError.unavailable(reason) }
    func suggestTriage(thread: AssistantThreadContext) async throws -> TriageSuggestion { throw MailAssistantError.unavailable(reason) }
    func suggestThreadActions(thread: AssistantThreadContext) async throws -> [ThreadActionSuggestion] { throw MailAssistantError.unavailable(reason) }
    func draftReply(to received: String, instruction: String?) async throws -> String { throw MailAssistantError.unavailable(reason) }
}

/// Observable environment holder so SwiftUI views consume a `MailAssistant`
/// without knowing the implementation. Holds the active assistant built from
/// the user's AI settings (R2): Apple on-device by default, with explicit
/// consent gating for anything that sends content off the Mac.
@MainActor
@Observable
final class AssistantProvider {
    private(set) var settings: AIAssistantSettings
    private(set) var assistant: any MailAssistant

    init(settings: AIAssistantSettings = AIAssistantSettings()) {
        self.settings = settings
        self.assistant = Self.makeAssistant(for: settings)
    }

    /// Swaps in the assistant for new settings; called at launch (after the
    /// persisted preference loads) and whenever the AI pane saves.
    func apply(_ newSettings: AIAssistantSettings) {
        settings = newSettings
        assistant = Self.makeAssistant(for: newSettings)
    }

    /// Loads the persisted preference once the database is ready. Rebuilding
    /// on launch keeps the first-run default (Apple on-device) until then.
    func loadPersisted(localStore: LocalMailStore = .shared) async {
        guard let db = localStore.database else { return }
        if let saved = try? await db.appPreference(key: AppPreferenceKey.assistant, as: AIAssistantSettings.self), let saved {
            apply(saved)
        }
    }

    /// "Who is answering" label shown wherever the assistant acts (AI-10).
    var disclosure: String { "Assistant: \(settings.disclosure)" }

    static func makeAssistant(for settings: AIAssistantSettings) -> any MailAssistant {
        switch settings.provider {
        case .appleOnDevice:
            return FoundationModelsAssistant()
        case .openAICompatible, .anthropic:
            let keychainKey = AIAssistantConfig.keychainKey(for: settings.provider)
            let apiKey = keychainKey.flatMap { AIKeychainSecretStore().secret(forKey: $0) }
            if let issue = AIAssistantConfig.validate(settings, hasAPIKey: apiKey?.isEmpty == false) {
                return UnavailableAssistant(reason: issue.message)
            }
            switch settings.provider {
            case .openAICompatible:
                return OpenAICompatibleAssistant(baseURL: settings.effectiveBaseURL ?? "", apiKey: apiKey, model: settings.trimmedModelID)
            case .anthropic:
                return AnthropicAssistant(baseURL: settings.effectiveBaseURL ?? "", apiKey: apiKey ?? "", model: settings.trimmedModelID)
            case .appleOnDevice:
                return FoundationModelsAssistant()
            }
        }
    }
}
