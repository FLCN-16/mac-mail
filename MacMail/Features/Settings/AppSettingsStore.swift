import Foundation
import MailCore
import MailStorage
import Observation

/// Typed settings backing store (Phase 2.1).
///
/// Every pane reads and writes real Codable structs persisted in the
/// `app_preferences` SQLite table — never stringly UserDefaults blobs.
@MainActor @Observable
final class AppSettingsStore {
    private(set) var general: AppPreferenceKey.GeneralSettings
    private(set) var appearance: AppPreferenceKey.AppearanceSettings
    private(set) var privacy: AppPreferenceKey.PrivacySettings
    private(set) var assistant: AIAssistantSettings
    private(set) var onboarding: AppPreferenceKey.OnboardingSettings
    private(set) var notifications: AppPreferenceKey.NotificationSettings
    private(set) var lastError: String?

    private let localStore: LocalMailStore

    init(localStore: LocalMailStore = .shared) {
        self.localStore = localStore
        // Defaults before the first load; load() overwrites from the DB.
        general = AppPreferenceKey.GeneralSettings()
        appearance = AppPreferenceKey.AppearanceSettings()
        privacy = AppPreferenceKey.PrivacySettings()
        assistant = AIAssistantSettings()
        onboarding = AppPreferenceKey.OnboardingSettings()
        notifications = AppPreferenceKey.NotificationSettings()
    }

    func load() async {
        guard let db = localStore.database else { return }
        do {
            general = (try await db.appPreference(key: AppPreferenceKey.general, as: AppPreferenceKey.GeneralSettings.self)) ?? general
            appearance = (try await db.appPreference(key: AppPreferenceKey.appearance, as: AppPreferenceKey.AppearanceSettings.self)) ?? appearance
            privacy = (try await db.appPreference(key: AppPreferenceKey.privacy, as: AppPreferenceKey.PrivacySettings.self)) ?? privacy
            assistant = (try await db.appPreference(key: AppPreferenceKey.assistant, as: AIAssistantSettings.self)) ?? assistant
            onboarding = (try await db.appPreference(key: AppPreferenceKey.onboarding, as: AppPreferenceKey.OnboardingSettings.self)) ?? onboarding
            notifications = (try await db.appPreference(key: AppPreferenceKey.notifications, as: AppPreferenceKey.NotificationSettings.self)) ?? notifications
        } catch {
            lastError = "Could not read settings: \(error.localizedDescription)"
        }
    }

    func setGeneral(_ value: AppPreferenceKey.GeneralSettings) {
        general = value
        persist(key: AppPreferenceKey.general, value: value)
    }

    func setAppearance(_ value: AppPreferenceKey.AppearanceSettings) {
        appearance = value
        persist(key: AppPreferenceKey.appearance, value: value)
    }

    func setPrivacy(_ value: AppPreferenceKey.PrivacySettings) {
        privacy = value
        persist(key: AppPreferenceKey.privacy, value: value)
    }

    func setAssistant(_ value: AIAssistantSettings) {
        assistant = value
        persist(key: AppPreferenceKey.assistant, value: value)
    }

    func setOnboarding(_ value: AppPreferenceKey.OnboardingSettings) {
        onboarding = value
        persist(key: AppPreferenceKey.onboarding, value: value)
    }

    func setNotifications(_ value: AppPreferenceKey.NotificationSettings) {
        notifications = value
        persist(key: AppPreferenceKey.notifications, value: value)
    }

    private func persist<T: Codable & Equatable & Sendable>(key: String, value: T) {
        guard let db = localStore.database else { return }
        Task {
            do {
                try await db.setAppPreference(key: key, value: value)
            } catch {
                lastError = "Could not save settings: \(error.localizedDescription)"
            }
        }
    }
}
