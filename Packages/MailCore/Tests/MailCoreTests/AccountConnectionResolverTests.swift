import Foundation
import MailCore
import Testing

/// R1: endpoint resolution and transport-security handling for manual and
/// provider accounts — the pure logic behind connect and diagnostics.
@Suite("R1 — Account connection resolver")
struct AccountConnectionResolverTests {

    // MARK: Provider-domain fallbacks

    @Test("Provider domain fills missing hosts with imap./smtp. prefixes")
    func domainFallback() throws {
        let incoming = try AccountConnectionResolver.incoming(domain: "example.com", host: nil, port: nil, security: nil)
        #expect(incoming.host == "imap.example.com")
        #expect(incoming.port == 993)
        #expect(incoming.security == .implicitTLS)

        let outgoing = try AccountConnectionResolver.outgoing(domain: "example.com", host: nil, port: nil, security: nil, providerDefaultsToSTARTTLS: false)
        #expect(outgoing.host == "smtp.example.com")
        #expect(outgoing.port == 465)
        #expect(outgoing.security == .implicitTLS)
    }

    @Test("Explicit setup values override the domain fallback")
    func setupOverridesDomain() throws {
        let incoming = try AccountConnectionResolver.incoming(domain: "example.com", host: " mail.custom.dev ", port: 10993, security: .startTLS)
        #expect(incoming.host == "mail.custom.dev")
        #expect(incoming.port == 10993)
        #expect(incoming.security == .startTLS)
    }

    // MARK: Manual (.other) accounts

    @Test("Manual account without any host fails loudly instead of guessing")
    func manualAccountRequiresHosts() {
        #expect(throws: AccountConnectionError.missingIncomingHost) {
            try AccountConnectionResolver.incoming(domain: nil, host: nil, port: nil, security: nil)
        }
        #expect(throws: AccountConnectionError.missingOutgoingHost) {
            try AccountConnectionResolver.outgoing(domain: nil, host: "smtp.mine.dev", port: nil, security: nil, providerDefaultsToSTARTTLS: false)
        }
    }

    @Test("Manual account with explicit hosts and every transport security resolves verbatim")
    func manualAccountExplicitSecurity() throws {
        for security in MailTransportSetting.allCases {
            let endpoint = try AccountConnectionResolver.incoming(domain: nil, host: "imap.mine.dev", port: 141, security: security)
            #expect(endpoint.host == "imap.mine.dev")
            #expect(endpoint.port == 141)
            #expect(endpoint.security == security)
        }
    }

    // MARK: iCloud STARTTLS heritage

    @Test("Provider that defaults to STARTTLS gets port 587 and STARTTLS when unset")
    func startTLSProviderDefaults() throws {
        let endpoint = try AccountConnectionResolver.outgoing(domain: "mail.me.com", host: nil, port: nil, security: nil, providerDefaultsToSTARTTLS: true)
        #expect(endpoint.host == "smtp.mail.me.com")
        #expect(endpoint.port == 587)
        #expect(endpoint.security == .startTLS)
    }

    @Test("Explicit security beats the provider STARTTLS default")
    func explicitSecurityBeatsProviderDefault() throws {
        let endpoint = try AccountConnectionResolver.outgoing(domain: "mail.me.com", host: nil, port: 2465, security: .implicitTLS, providerDefaultsToSTARTTLS: true)
        #expect(endpoint.port == 2465)
        #expect(endpoint.security == .implicitTLS)
    }

    // MARK: Port validation

    @Test("Out-of-range ports are rejected")
    func invalidPorts() {
        #expect(throws: AccountConnectionError.invalidPort) {
            try AccountConnectionResolver.incoming(domain: nil, host: "h", port: 0, security: nil)
        }
        #expect(throws: AccountConnectionError.invalidPort) {
            try AccountConnectionResolver.incoming(domain: nil, host: "h", port: 65536, security: nil)
        }
        #expect(throws: AccountConnectionError.invalidPort) {
            try AccountConnectionResolver.outgoing(domain: nil, host: "h", port: -1, security: nil, providerDefaultsToSTARTTLS: false)
        }
    }

    // MARK: Transport setting serialization

    @Test("Transport setting round-trips; unencrypted serializes as none")
    func transportSettingCodable() throws {
        for setting in MailTransportSetting.allCases {
            let data = try JSONEncoder().encode([setting])
            let decoded = try JSONDecoder().decode([MailTransportSetting].self, from: data)
            #expect(decoded == [setting])
        }
        #expect(MailTransportSetting.unencrypted.rawValue == "none")
    }

    // MARK: Diagnostics summary

    @Test("Endpoint test result summarizes latency, errors, and untested state")
    func endpointTestResultSummary() {
        #expect(MailEndpointTestResult().summary == "Not tested")
        #expect(MailEndpointTestResult().isSuccess == false)
        let ok = MailEndpointTestResult(latencyMs: 42)
        #expect(ok.summary == "42 ms")
        #expect(ok.isSuccess == true)
        let failed = MailEndpointTestResult(errorMessage: "Connection refused")
        #expect(failed.summary == "Connection refused")
        #expect(failed.isSuccess == false)
    }
}
