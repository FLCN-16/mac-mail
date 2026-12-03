import Foundation

/// Typed application preferences (Phase 2.1).
///
/// The settings screen never reads stringly UserDefaults blobs: every value is
/// a Codable struct stored as JSON in the `app_preferences` table. Keys are
/// compile-time constants, values are decoded into their real types.
public struct AppPreferenceRecord<T: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    public var value: T
    public var updatedAt: Date

    public init(value: T, updatedAt: Date = .now) {
        self.value = value
        self.updatedAt = updatedAt
    }
}

/// Well-known preference keys with their typed payloads.
public enum AppPreferenceKey {
    public struct GeneralSettings: Codable, Equatable, Sendable {
        public var undoSendDelaySeconds: Double
        public var autoCheckForNewMail: Bool
        public var groupByDate: Bool
        /// Raw value of `KeyboardShortcutPreset` (MailCore). Optional so older
        /// persisted JSON decodes as the default preset.
        public var shortcutPreset: String?

        public init(
            undoSendDelaySeconds: Double = 0,
            autoCheckForNewMail: Bool = true,
            groupByDate: Bool = true,
            shortcutPreset: String? = nil
        ) {
            self.undoSendDelaySeconds = undoSendDelaySeconds
            self.autoCheckForNewMail = autoCheckForNewMail
            self.groupByDate = groupByDate
            self.shortcutPreset = shortcutPreset
        }
    }

    public struct AppearanceSettings: Codable, Equatable, Sendable {
        public enum Mode: String, Codable, Sendable, CaseIterable {
            case system, light, dark
        }

        public var mode: Mode
        public var densityCompact: Bool

        public init(mode: Mode = .system, densityCompact: Bool = false) {
            self.mode = mode
            self.densityCompact = densityCompact
        }
    }

    public struct PrivacySettings: Codable, Equatable, Sendable {
        public var blockRemoteContentByDefault: Bool
        public var warnOnSuspiciousLinks: Bool
        public var showOutboundPathsDashboard: Bool

        public init(
            blockRemoteContentByDefault: Bool = true,
            warnOnSuspiciousLinks: Bool = true,
            showOutboundPathsDashboard: Bool = true
        ) {
            self.blockRemoteContentByDefault = blockRemoteContentByDefault
            self.warnOnSuspiciousLinks = warnOnSuspiciousLinks
            self.showOutboundPathsDashboard = showOutboundPathsDashboard
        }
    }

    /// First-run onboarding completion (R2). A separate key so existing
    /// `app.general` JSON keeps decoding unchanged.
    public struct OnboardingSettings: Codable, Equatable, Sendable {
        public var completedAt: Date?

        public init(completedAt: Date? = nil) {
            self.completedAt = completedAt
        }

        public var isCompleted: Bool { completedAt != nil }
    }

    /// NCH-08: notch-surface and notification preferences. A separate key so
    /// existing `app.general` JSON keeps decoding unchanged (onboarding precedent).
    public struct NotificationSettings: Codable, Equatable, Sendable {
        public var notchSurfaceEnabled: Bool

        public init(notchSurfaceEnabled: Bool = true) {
            self.notchSurfaceEnabled = notchSurfaceEnabled
        }
    }

    public static let general = "app.general"
    public static let appearance = "app.appearance"
    public static let privacy = "app.privacy"
    public static let assistant = "app.assistant"
    public static let onboarding = "app.onboarding"
    public static let notifications = "app.notifications"
}
