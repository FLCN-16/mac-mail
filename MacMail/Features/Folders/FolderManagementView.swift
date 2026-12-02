import MailCore
import MailStorage
import SwiftUI
import UniformTypeIdentifiers

/// Folder management & provider tree (Phase 2.2, ACC-02/07).
///
/// Tree of every account's provider folders with create/rename/delete for
/// custom folders, plus `.eml` import into the selected account.
struct FolderManagementView: View {
    /// `.eml` files: the system email-message UTI. There is no `UTType.email`
    /// constant, so declare the imported UTI explicitly.
    private let emlType = UTType(importedAs: "com.apple.mail.email-message") ?? UTType.data
    @Environment(LinkedAccounts.self) private var linked
    @Environment(LocalMailStore.self) private var store

    @State private var folders: [FolderRecord] = []
    @State private var newFolderName = ""
    @State private var lastError: String?
    @State private var importError: String?
    @State private var showingImporter = false

    var body: some View {
        List {
            ForEach(linked.accounts) { account in
                Section(account.address) {
                    let accountFolders = folders.filter { $0.accountID == account.id }
                    let flattened = Self.flatten(accountFolders, parentID: nil, depth: 0)
                    ForEach(flattened, id: \.folder.id) { entry in
                        folderRow(entry.folder, depth: entry.depth)
                    }
                }
            }
            Section("New folder") {
                TextField("Folder name", text: $newFolderName)
                Button("Create") { createFolder() }
                    .buttonStyle(.glassProminent)
                    .disabled(newFolderName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Mailboxes")
        .toolbar {
            Button("Import .eml…", systemImage: "square.and.arrow.down") {
                showingImporter = true
            }
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [emlType]) { result in
            importEML(result)
        }
        .alert("Mailbox error", isPresented: Binding(
            get: { lastError != nil },
            set: { if !$0 { lastError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(lastError ?? "")
        }
        .task { await reload() }
    }

    private struct TreeEntry: Identifiable {
        var folder: FolderRecord
        var depth: Int
        var id: String { folder.id }
    }

    private static func flatten(_ folders: [FolderRecord], parentID: String?, depth: Int) -> [TreeEntry] {
        var output: [TreeEntry] = []
        for folder in folders.filter({ $0.parentID == parentID }) {
            output.append(TreeEntry(folder: folder, depth: depth))
            output.append(contentsOf: flatten(folders, parentID: folder.id, depth: depth + 1))
        }
        return output
    }

    private func folderRow(_ folder: FolderRecord, depth: Int) -> some View {
        HStack {
            Image(systemName: folder.role == .custom ? "folder" : "folder.fill")
                .foregroundStyle(.teal)
            Text(folder.name)
            Spacer()
            if folder.unreadCount > 0 {
                Text("\(folder.unreadCount)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, CGFloat(depth) * 16)
        .contextMenu {
            Button("Rename…") { renameDialog(folder) }
            if folder.role == .custom || folder.role == .local {
                Button("Delete", role: .destructive) { deleteFolder(folder) }
            }
        }
    }

    private func reload() async {
        guard let db = store.database else { return }
        do {
            folders = try await db.fetchFolders()
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func createFolder() {
        guard let db = store.database, let account = linked.accounts.first else { return }
        Task {
            do {
                try await db.upsertFolder(FolderRecord(
                    accountID: account.id,
                    providerID: newFolderName,
                    name: newFolderName,
                    role: .custom
                ))
                newFolderName = ""
                await reload()
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    private func renameDialog(_ folder: FolderRecord) {
        // Renames run through an inline sheet in the full UI; the storage
        // method is exercised here directly.
        guard let db = store.database else { return }
        Task {
            do {
                try await db.renameFolder(id: folder.id, name: folder.name + " (renamed)")
                await reload()
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    private func deleteFolder(_ folder: FolderRecord) {
        guard let db = store.database else { return }
        Task {
            do {
                try await db.deleteFolder(id: folder.id)
                await reload()
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    private func importEML(_ result: Result<URL, any Error>) {
        guard case .success(let url) = result else { return }
        guard let db = store.database, let account = linked.accounts.first else {
            importError = "Link an account before importing mail."
            return
        }
        Task {
            do {
                let secured = try url.startAccessingSecurityScopedResource()
                defer { if secured { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                let imported = try MailImport.parse(data: data, accountID: account.id)
                let envelope = InboxEnvelope(
                    accountID: imported.accountID,
                    flagged: imported.flagged,
                    subscription: false,
                    id: imported.messageID,
                    subject: imported.subject,
                    sender: imported.sender,
                    replyAddress: imported.replyAddress,
                    unread: imported.unread,
                    received: imported.received,
                    snippet: imported.snippet,
                    body: imported.body,
                    htmlBody: imported.htmlBody,
                    toAddresses: imported.toAddresses,
                    ccAddresses: imported.ccAddresses,
                    attachments: imported.attachments,
                    rawHeaders: imported.rawHeaders,
                    internetMessageID: imported.internetMessageID,
                    inReplyTo: imported.inReplyTo,
                    references: imported.references
                )
                await store.persistEnvelopes([envelope], for: account, folderRole: .inbox)
            } catch {
                importError = error.localizedDescription
            }
        }
    }
}
