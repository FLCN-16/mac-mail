import MailCore
import MailStorage
import SwiftUI

/// Search UX (Phase 2.3, SRC-01–04, 07).
///
/// Surfaces the existing `MailSearchQuery.parse` operator grammar with scope
/// chips, renders FTS highlight ranges, and merges provider-side results with
/// local ones via `SearchMerger` (dedupe by internet message id).
struct SearchResultsView: View {
    @Environment(LinkedAccounts.self) private var linked
    @Environment(LocalMailStore.self) private var store

    @Binding var searchText: String

    @State private var scopeAccountID: String? = nil
    @State private var scopeTagID: String? = nil
    @State private var scopeFolderRole: FolderRole? = nil
    @State private var localResults: [SearchMatch] = []
    @State private var remoteOnly: [SearchMerger.RemoteHit] = []
    @State private var coverageLabel = "Local"
    @State private var isSearchingRemote = false
    @State private var lastError: String?

    /// Operator cheatsheet shown under the field — the parser's exact tokens.
    static let operatorHints = [
        "from:", "to:", "subject:", "has:attachment", "is:unread",
        "is:flagged", "in:", "label:", "category:", "after:", "before:"
    ]

    var body: some View {
        VStack(spacing: 0) {
            scopeChips
            resultLimits
            resultList
        }
        .task(id: searchIdentity) { await runSearch() }
    }

    private var searchIdentity: String {
        searchText + "|" + (scopeAccountID ?? "") + "|" + (scopeTagID ?? "") + "|" + (scopeFolderRole?.rawValue ?? "")
    }

    // MARK: - Scope chips (SRC-03)

    private var scopeChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    Button("All accounts") { scopeAccountID = nil }
                    ForEach(linked.accounts) { account in
                        Button(account.address) { scopeAccountID = account.id }
                    }
                } label: {
                    chipLabel(icon: "at", text: scopeAccountID.flatMap { id in linked.accounts.first { $0.id == id }?.address } ?? "All accounts")
                }
                Menu {
                    Button("Any folder") { scopeFolderRole = nil }
                    ForEach(FolderRole.allCases.filter { $0 != .custom && $0 != .label }, id: \.self) { role in
                        Button(role.rawValue.capitalized) { scopeFolderRole = role }
                    }
                } label: {
                    chipLabel(icon: "folder", text: scopeFolderRole?.rawValue.capitalized ?? "Any folder")
                }
                ForEach(store.tags) { tag in
                    Button {
                        scopeTagID = scopeTagID == tag.id ? nil : tag.id
                    } label: {
                        chipLabel(icon: "tag", text: tag.name, active: scopeTagID == tag.id)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
    }

    private func chipLabel(icon: String, text: String, active: Bool = false) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
            Text(text).lineLimit(1)
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(active ? Color.accentColor : .clear))
    }

    @ViewBuilder
    private var resultLimits: some View {
        if !localResults.isEmpty || !remoteOnly.isEmpty {
            HStack {
                Text(coverageLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if isSearchingRemote {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Text(operatorHint).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
            }
            .padding(.horizontal)
        }
    }

    private var operatorHint: String {
        "Operators: " + Self.operatorHints.prefix(4).joined(separator: " ")
    }

    // MARK: - Results

    private var resultList: some View {
        List {
            ForEach(localResults) { match in
                HighlightedSearchRow(match: match, queryTokens: parsedTokens)
            }
            ForEach(remoteOnly, id: \.subject) { hit in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(hit.subject).font(.headline).lineLimit(1)
                        Spacer()
                        Text("Server").font(.caption2).foregroundStyle(.teal)
                    }
                    Text(hit.sender).font(.caption).foregroundStyle(.secondary)
                    if !hit.snippet.isEmpty {
                        Text(hit.snippet).font(.caption).lineLimit(2).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
            if isSearchingRemote && localResults.isEmpty && remoteOnly.isEmpty {
                ContentUnavailableView("Searching", systemImage: "magnifyingglass")
            }
        }
        .listStyle(.inset)
    }

    private var parsedTokens: [String] {
        searchText.split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { !$0.contains(":") }
    }

    private func runSearch() async {
        guard let db = store.database else { return }
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            localResults = []
            remoteOnly = []
            coverageLabel = "Local"
            return
        }

        let accountIDs = scopeAccountID.map { [$0] } ?? linked.accounts.map(\.id)
        var query = MailSearchQuery.parse(
            trimmed,
            accountIDs: accountIDs,
            excludeSpamAndTrash: scopeFolderRole == nil,
            limit: 100
        )
        if let scopeFolderRole { query.folderRole = scopeFolderRole }
        if let scopeTagID { query.tagIDs = [scopeTagID] }

        do {
            localResults = try await db.searchMessages(query: query)
        } catch {
            lastError = error.localizedDescription
            return
        }

        // Provider-side search (SRC-02/07) runs after local results render.
        guard linked.accounts.isEmpty == false else { return }
        isSearchingRemote = true
        defer { isSearchingRemote = false }
        var remote: [SearchMerger.RemoteHit] = []
        for account in linked.accounts where scopeAccountID == nil || scopeAccountID == account.id {
            if let hits = try? await linked.remoteSearch(account: account, text: trimmed) {
                remote.append(contentsOf: hits)
            }
        }
        let merged = SearchMerger.merge(
            localIDs: localResults.map(\.id),
            localInternetMessageIDs: localResults.map { $0.message.internetMessageID },
            remote: remote
        )
        remoteOnly = merged.remoteOnly
        coverageLabel = merged.coverageLabel
    }
}

/// A search row with FTS-highlighted snippet ranges rendered bold.
struct HighlightedSearchRow: View {
    let match: SearchMatch
    let queryTokens: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(match.message.fromName ?? match.message.fromAddress)
                    .font(.headline)
                Spacer()
                Text(match.message.receivedAt, style: .date)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(match.message.subject).lineLimit(1)
            Text(highlightedSnippet)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(.vertical, 2)
    }

    /// Splits the snippet into highlighted (query token) and plain runs.
    private var highlightedSnippet: AttributedString {
        var attributed = AttributedString(match.highlightedSnippet)
        for token in queryTokens where !token.isEmpty {
            var searchStart = attributed.startIndex
            while let range = attributed[searchStart...].range(of: token, options: [.caseInsensitive, .diacriticInsensitive]) {
                attributed[range].font = .caption.bold()
                attributed[range].foregroundColor = .primary
                searchStart = range.upperBound
            }
        }
        return attributed
    }
}
