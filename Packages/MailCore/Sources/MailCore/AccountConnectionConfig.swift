import Foundation

/// Transport-security choice for a manual account's IMAP/SMTP endpoints (R1).
/// Stored by raw value in the account setup JSON; `unencrypted` serializes as
/// `"none"` so stored configs read naturally.
public enum MailTransportSetting: String, Codable, CaseIterable, Sendable {
    /// TLS from the first byte (993/465 style).
    case implicitTLS
    /// Plaintext connect, then upgrade in-band (587 style).
    case startTLS
    /// No transport encryption. Only for endpoints the user explicitly trusts.
    case unencrypted = "none"

    public var title: String {
        switch self {
        case .implicitTLS: "SSL/TLS"
        case .startTLS: "STARTTLS"
        case .unencrypted: "None (insecure)"
        }
    }
}

/// One resolved server endpoint: host, port, and transport security.
public struct ResolvedMailEndpoint: Equatable, Sendable {
    public var host: String
    public var port: Int
    public var security: MailTransportSetting

    public init(host: String, port: Int, security: MailTransportSetting) {
        self.host = host
        self.port = port
        self.security = security
    }
}

public enum AccountConnectionError: Error, Equatable, Sendable {
    case missingIncomingHost
    case missingOutgoingHost
    case invalidPort

    public var message: String {
        switch self {
        case .missingIncomingHost: "Enter the incoming (IMAP) server host."
        case .missingOutgoingHost: "Enter the outgoing (SMTP) server host."
        case .invalidPort: "Ports must be between 1 and 65535."
        }
    }
}

/// Pure resolution of a mail account's effective endpoints, shared by the
/// connect path and the diagnostics test (R1). Setup values win; provider
/// domain defaults (`imap.<domain>`, `smtp.<domain>`) fill the gaps; a manual
/// account with neither fails loudly instead of guessing.
public enum AccountConnectionResolver {

    public static func incoming(
        domain: String?,
        host: String?,
        port: Int?,
        security: MailTransportSetting?
    ) throws -> ResolvedMailEndpoint {
        guard let host = effectiveHost(host, domain: domain, prefix: "imap.") else {
            throw AccountConnectionError.missingIncomingHost
        }
        return ResolvedMailEndpoint(
            host: host,
            port: try effectivePort(port, fallback: 993),
            security: security ?? .implicitTLS
        )
    }

    public static func outgoing(
        domain: String?,
        host: String?,
        port: Int?,
        security: MailTransportSetting?,
        providerDefaultsToSTARTTLS: Bool
    ) throws -> ResolvedMailEndpoint {
        guard let host = effectiveHost(host, domain: domain, prefix: "smtp.") else {
            throw AccountConnectionError.missingOutgoingHost
        }
        return ResolvedMailEndpoint(
            host: host,
            port: try effectivePort(port, fallback: providerDefaultsToSTARTTLS ? 587 : 465),
            security: security ?? (providerDefaultsToSTARTTLS ? .startTLS : .implicitTLS)
        )
    }

    private static func effectiveHost(_ host: String?, domain: String?, prefix: String) -> String? {
        if let trimmed = host?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            return trimmed
        }
        guard let domain, !domain.isEmpty else { return nil }
        return prefix + domain
    }

    private static func effectivePort(_ port: Int?, fallback: Int) throws -> Int {
        guard let port else { return fallback }
        guard (1...65535).contains(port) else { throw AccountConnectionError.invalidPort }
        return port
    }
}

/// Result of one endpoint's connection test, for the Accounts & diagnostics
/// pane (R1). The app target fills it; the summary is pure and tested.
public struct MailEndpointTestResult: Equatable, Sendable {
    public var latencyMs: Int?
    public var errorMessage: String?

    public init(latencyMs: Int? = nil, errorMessage: String? = nil) {
        self.latencyMs = latencyMs
        self.errorMessage = errorMessage
    }

    public var isSuccess: Bool { errorMessage == nil && latencyMs != nil }

    public var summary: String {
        if let errorMessage { return errorMessage }
        guard let latencyMs else { return "Not tested" }
        return "\(latencyMs) ms"
    }
}
