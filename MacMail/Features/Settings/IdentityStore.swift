import Foundation
import MailCore
import MailStorage
import Observation

/// Alias, signature, and template management (ACC-04/05, CMP-06).
///
/// All CRUD runs through `MailDatabase`'s existing record APIs; this store is
/// the MainActor bridge the settings screen and compose read.
@MainActor @Observable
final class IdentityStore {
    private(set) var identitiesByAccount: [String: [IdentityRecord]] = [:]
    private(set) var signatures: [SignatureRecord] = []
    private(set) var templates: [TemplateRecord] = []
    private(set) var lastError: String?

    private let localStore: LocalMailStore

    init(localStore: LocalMailStore = .shared) {
        self.localStore = localStore
    }

    func refresh(accountIDs: [String]) async {
        guard let db = localStore.database else { return }
        do {
            var map: [String: [IdentityRecord]] = [:]
            for accountID in accountIDs {
                map[accountID] = try await db.fetchIdentities(accountID: accountID)
            }
            identitiesByAccount = map
            signatures = try await db.fetchSignatures()
            templates = try await db.fetchTemplates()
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Aliases

    func addAlias(accountID: String, address: String, displayName: String, isDefault: Bool = false) {
        guard let db = localStore.database else { return }
        Task {
            do {
                // upsertIdentity clears other defaults in the same transaction
                // when isDefault is set.
                try await db.upsertIdentity(IdentityRecord(
                    accountID: accountID,
                    address: address,
                    displayName: displayName,
                    isDefault: isDefault
                ))
                await refresh(accountIDs: [accountID])
            } catch {
                lastError = "Could not save the alias: \(error.localizedDescription)"
            }
        }
    }

    /// Removes an alias unless it is the account's last one — every account
    /// needs at least one sending identity.
    func deleteAlias(_ identity: IdentityRecord) {
        guard let db = localStore.database else { return }
        Task {
            do {
                let remaining = try await db.fetchIdentities(accountID: identity.accountID)
                guard remaining.count > 1 else {
                    lastError = "An account needs at least one sending address."
                    return
                }
                try await db.deleteIdentity(id: identity.id)
                await refresh(accountIDs: [identity.accountID])
            } catch {
                lastError = "Could not remove the alias: \(error.localizedDescription)"
            }
        }
    }

    func setDefault(_ identity: IdentityRecord) {
        guard let db = localStore.database else { return }
        Task {
            do {
                try await db.upsertIdentity(IdentityRecord(
                    id: identity.id,
                    accountID: identity.accountID,
                    address: identity.address,
                    displayName: identity.displayName,
                    signatureID: identity.signatureID,
                    isDefault: true
                ))
                await refresh(accountIDs: [identity.accountID])
            } catch {
                lastError = "Could not set the default identity: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Signatures

    func upsertSignature(_ signature: SignatureRecord) {
        guard let db = localStore.database else { return }
        Task {
            do {
                try await db.upsertSignature(signature)
                await refresh(accountIDs: [])
            } catch {
                lastError = "Could not save the signature: \(error.localizedDescription)"
            }
        }
    }

    func deleteSignature(_ signature: SignatureRecord) {
        guard let db = localStore.database else { return }
        Task {
            do {
                try await db.deleteSignature(id: signature.id)
                await refresh(accountIDs: [])
            } catch {
                lastError = "Could not delete the signature: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Templates

    func upsertTemplate(_ template: TemplateRecord) {
        guard let db = localStore.database else { return }
        Task {
            do {
                try await db.upsertTemplate(template)
                await refresh(accountIDs: [])
            } catch {
                lastError = "Could not save the template: \(error.localizedDescription)"
            }
        }
    }

    func deleteTemplate(_ template: TemplateRecord) {
        guard let db = localStore.database else { return }
        Task {
            do {
                try await db.deleteTemplate(id: template.id)
                await refresh(accountIDs: [])
            } catch {
                lastError = "Could not delete the template: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Reply identity (ACC-04)

    /// Resolves the sending address for a reply to the given recipients,
    /// falling back to the account default.
    func resolvedReplyIdentity(accountID: String, to: [String], cc: [String] = []) -> IdentityRecord? {
        let candidates = (identitiesByAccount[accountID] ?? []).map(\.address)
        guard let resolved = IdentityResolution.resolve(identities: candidates, toRecipients: to, ccRecipients: cc) else {
            return nil
        }
        return identitiesByAccount[accountID]?.first { $0.address == resolved }
    }

    /// Rendered signature for an identity, with template variables applied.
    func signature(for identity: IdentityRecord?, variables: [String: String] = [:]) -> String {
        guard let identity, let signatureID = identity.signatureID,
              let record = signatures.first(where: { $0.id == signatureID }) else {
            return ""
        }
        return TemplateRenderer.render(record.plainBody.isEmpty ? record.htmlBody : record.plainBody, variables: variables)
    }
}
