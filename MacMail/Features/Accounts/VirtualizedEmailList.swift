import AppKit
import MailCore
import MailStorage
import SwiftUI

// MARK: - Precomputed Row Models

enum RowTint: Equatable, Sendable {
    case rgb(Int)
    case systemCyan
    case systemRed
    case systemBlue
    case systemPurple
    case systemIndigo
    case systemGray
    case accent

    init(provider: MailIdentity.Provider?, setupColorRGB: Int?) {
        if let setupColorRGB {
            self = .rgb(setupColorRGB)
            return
        }
        switch provider {
        case .icloud: self = .systemCyan
        case .gmail: self = .systemRed
        case .outlook: self = .systemBlue
        case .yahoo: self = .systemPurple
        case .fastmail: self = .systemIndigo
        case .other: self = .systemGray
        case nil: self = .accent
        }
    }

    var nsColor: NSColor {
        switch self {
        case .rgb(let rgb):
            NSColor(
                srgbRed: CGFloat((rgb >> 16) & 255) / 255.0,
                green: CGFloat((rgb >> 8) & 255) / 255.0,
                blue: CGFloat(rgb & 255) / 255.0,
                alpha: 1.0
            )
        case .systemCyan: .systemCyan
        case .systemRed: .systemRed
        case .systemBlue: .systemBlue
        case .systemPurple: .systemPurple
        case .systemIndigo: .systemIndigo
        case .systemGray: .gray
        case .accent: .controlAccentColor
        }
    }
}

struct InboxRowPresentation: Equatable, Sendable {
    let contentFingerprint: Int
    let senderDisplayName: String
    let senderAddress: String
    let senderInitials: String
    let avatarSource: EmailAvatarSource?
    let isVerifiedSender: Bool
    let hasAuthenticationFailure: Bool
    let hasUnsubscribeOption: Bool
    let trackerCount: Int
    let hasPrivacyFindings: Bool
    let cleanSnippet: String
    let formattedDate: String
    let attachmentCount: Int
    let firstAttachmentName: String?
    let isFullAnalysis: Bool

    static func fingerprint(for envelope: InboxEnvelope) -> Int {
        var hasher = Hasher()
        hasher.combine(envelope.sender)
        hasher.combine(envelope.replyAddress)
        hasher.combine(envelope.subject)
        hasher.combine(envelope.received)
        hasher.combine(envelope.snippet.count)
        hasher.combine(envelope.htmlBody?.count ?? 0)
        hasher.combine(envelope.attachments.count)
        hasher.combine(envelope.attachments.first?.filename)
        hasher.combine(envelope.rawHeaders.count)
        return hasher.finalize()
    }

    /// Fast presentation built synchronously without running HTML sanitization or heavy header parsing.
    static func quick(from envelope: InboxEnvelope, now: Date = .now) -> InboxRowPresentation {
        let senderParticipant = MIMEParser.parseParticipantList(envelope.sender).first
            ?? EmailParticipant(name: envelope.sender, address: envelope.replyAddress)
        let displayName = senderParticipant.displayName

        return InboxRowPresentation(
            contentFingerprint: fingerprint(for: envelope),
            senderDisplayName: displayName,
            senderAddress: senderParticipant.address,
            senderInitials: makeInitials(from: displayName),
            avatarSource: nil,
            isVerifiedSender: false,
            hasAuthenticationFailure: false,
            hasUnsubscribeOption: false,
            trackerCount: 0,
            hasPrivacyFindings: false,
            cleanSnippet: collapseWhitespace(envelope.snippet),
            formattedDate: formatDate(envelope.received, now: now),
            attachmentCount: envelope.attachments.count,
            firstAttachmentName: envelope.attachments.first?.filename,
            isFullAnalysis: false
        )
    }

    /// Full presentation including header verification, BIMI/header avatar source, and HTML tracker analysis.
    static func full(from envelope: InboxEnvelope, now: Date = .now) -> InboxRowPresentation {
        let senderParticipant = MIMEParser.parseParticipantList(envelope.sender).first
            ?? EmailParticipant(name: envelope.sender, address: envelope.replyAddress)
        let displayName = senderParticipant.displayName

        let verification = EmailHeaderAnalyzer.analyze(
            headers: envelope.rawHeaders,
            fromAddress: senderParticipant.address,
            replyToAddresses: MIMEParser.parseParticipantList(envelope.replyAddress).map(\.address)
        )

        let trackerCount: Int
        let hasPrivacyFindings: Bool
        if let html = envelope.htmlBody, !html.isEmpty {
            let sanitized = HTMLSanitizer.sanitize(html)
            trackerCount = sanitized.detectedTrackers.count
            hasPrivacyFindings = sanitized.totalPrivacyFindingsCount > 0
        } else {
            trackerCount = 0
            hasPrivacyFindings = false
        }

        return InboxRowPresentation(
            contentFingerprint: fingerprint(for: envelope),
            senderDisplayName: displayName,
            senderAddress: senderParticipant.address,
            senderInitials: makeInitials(from: displayName),
            avatarSource: verification.avatarSource,
            isVerifiedSender: verification.isVerifiedSender,
            hasAuthenticationFailure: verification.hasAuthenticationFailure,
            hasUnsubscribeOption: verification.hasUnsubscribeOption,
            trackerCount: trackerCount,
            hasPrivacyFindings: hasPrivacyFindings,
            cleanSnippet: collapseWhitespace(envelope.snippet),
            formattedDate: formatDate(envelope.received, now: now),
            attachmentCount: envelope.attachments.count,
            firstAttachmentName: envelope.attachments.first?.filename,
            isFullAnalysis: true
        )
    }

    private static func makeInitials(from name: String) -> String {
        let words = name.split(whereSeparator: { $0.isWhitespace || $0 == "." || $0 == "_" || $0 == "-" })
        let letters = words.compactMap(\.first).prefix(2)
        if letters.isEmpty {
            let first = String(name.prefix(1)).uppercased()
            return first.isEmpty ? "?" : first
        }
        return String(letters).uppercased()
    }

    private static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func formatDate(_ date: Date?, now: Date) -> String {
        guard let date else { return "" }
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

struct EmailListRowItem: Identifiable, Equatable {
    let id: String
    let accountID: String
    let accountLabel: String?
    let accountTint: RowTint
    let subject: String
    let tags: [TagRecord]
    let currentCategory: String
    let isUnread: Bool
    let isFlagged: Bool
    let isToReply: Bool
    let presentation: InboxRowPresentation
    /// Non-nil renders this row as a group-by-date header (INB-09).
    let groupHeader: String?

    init(
        id: String, accountID: String, accountLabel: String?, accountTint: RowTint,
        subject: String, tags: [TagRecord], currentCategory: String,
        isUnread: Bool, isFlagged: Bool, isToReply: Bool,
        presentation: InboxRowPresentation, groupHeader: String? = nil
    ) {
        self.id = id
        self.accountID = accountID
        self.accountLabel = accountLabel
        self.accountTint = accountTint
        self.subject = subject
        self.tags = tags
        self.currentCategory = currentCategory
        self.isUnread = isUnread
        self.isFlagged = isFlagged
        self.isToReply = isToReply
        self.presentation = presentation
        self.groupHeader = groupHeader
    }

    /// A date-section header row (no message content).
    static func groupHeader(_ title: String, index: Int) -> EmailListRowItem {
        EmailListRowItem(
            id: "group-\(title)-\(index)", accountID: "", accountLabel: nil, accountTint: .accent,
            subject: "", tags: [], currentCategory: "", isUnread: false, isFlagged: false,
            isToReply: false,
            presentation: InboxRowPresentation(
                contentFingerprint: 0, senderDisplayName: "", senderAddress: "", senderInitials: "",
                avatarSource: nil, isVerifiedSender: false, hasAuthenticationFailure: false,
                hasUnsubscribeOption: false, trackerCount: 0, hasPrivacyFindings: false,
                cleanSnippet: "", formattedDate: "", attachmentCount: 0, firstAttachmentName: nil,
                isFullAnalysis: false
            ),
            groupHeader: title
        )
    }

    var isGroupHeader: Bool { groupHeader != nil }

    var hasMetadataPills: Bool {
        accountLabel != nil
            || !tags.isEmpty
            || presentation.trackerCount > 0
            || presentation.hasUnsubscribeOption
            || presentation.attachmentCount > 0
    }
}

struct EmailListActions {
    let onSelect: (String) -> Void
    let onToggleFlag: (String) -> Void
    let onToggleUnread: (String) -> Void
    let onToggleToReply: (String) -> Void
    let onToggleTag: (TagRecord, String) -> Void
    let onSetCategory: (String, String) -> Void
    let onArchive: (String) -> Void
    let onTrash: (String) -> Void
    /// Pin/unpin from the context menu (INB-09).
    var onTogglePin: ((String) -> Void)? = nil
    /// Waiting on Them from the context menu (INB-05).
    var onToggleWaiting: ((String) -> Void)? = nil
    var isPinned: ((String) -> Bool)? = nil
    var isWaiting: ((String) -> Bool)? = nil
    /// Bulk apply over a multi-selection (INB-10); reports per-item failures.
    var onBulkApply: (([String], BulkAction) -> Void)? = nil
    /// Adds/removes a row from the bulk selection (context menu “Select”).
    var onToggleBulkSelect: ((String) -> Void)? = nil
    var isBulkSelected: ((String) -> Bool)? = nil
}

enum BulkAction {
    case markRead, flag, archive, trash, mute
}

// MARK: - Virtualized NSTableView Wrapper

struct VirtualizedEmailList: NSViewRepresentable {
    let items: [EmailListRowItem]
    let selectedID: String?
    let availableTags: [TagRecord]
    let allowHeaderAvatars: Bool
    let actions: EmailListActions
    /// Rows highlighted as part of a bulk selection (INB-10); nil disables
    /// multi-select highlighting.
    var multiSelectedIDs: Set<String>? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(actions: actions, availableTags: availableTags, allowHeaderAvatars: allowHeaderAvatars)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.contentInsets = NSEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)

        let tableView = InteractiveEmailTableView()
        tableView.backgroundColor = .clear
        tableView.headerView = nil
        tableView.intercellSpacing = NSSize(width: 0, height: 6)
        tableView.selectionHighlightStyle = .none
        tableView.style = .plain
        tableView.focusRingType = .none
        tableView.usesAutomaticRowHeights = false
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.floatsGroupRows = false
        tableView.rowSizeStyle = .custom

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("EmailRowColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator
        tableView.menuProvider = { [weak coordinator = context.coordinator] row in
            coordinator?.contextMenu(forRow: row)
        }
        tableView.onWidthChanged = { [weak coordinator = context.coordinator] newWidth in
            coordinator?.handleWidthChange(newWidth)
        }

        scrollView.documentView = tableView
        context.coordinator.tableView = tableView
        tableView.attachScrollObserver(to: scrollView)
        context.coordinator.apply(items: items, selectedID: selectedID)

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.actions = actions
        context.coordinator.availableTags = availableTags
        context.coordinator.allowHeaderAvatars = allowHeaderAvatars
        context.coordinator.multiSelectedIDs = multiSelectedIDs
        context.coordinator.apply(items: items, selectedID: selectedID)
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private static let cellIdentifier = NSUserInterfaceItemIdentifier("EmailRowCellView")
        private static let snippetFont = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)

        weak var tableView: InteractiveEmailTableView?
        var actions: EmailListActions
        var availableTags: [TagRecord]
        var allowHeaderAvatars: Bool
        var multiSelectedIDs: Set<String>? = nil

        private var items: [EmailListRowItem] = []
        private var currentSelectedID: String?
        private var heightCache: [String: CGFloat] = [:]
        private var measuredWidth: CGFloat = 0
        private var isUpdatingSelection = false

        init(actions: EmailListActions, availableTags: [TagRecord], allowHeaderAvatars: Bool) {
            self.actions = actions
            self.availableTags = availableTags
            self.allowHeaderAvatars = allowHeaderAvatars
        }

        func handleWidthChange(_ width: CGFloat) {
            guard abs(width - measuredWidth) > 1.0 else { return }
            measuredWidth = width
            heightCache.removeAll(keepingCapacity: true)
            guard let tableView, !items.isEmpty else { return }
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0
            tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<items.count))
            NSAnimationContext.endGrouping()
        }

        func apply(items newItems: [EmailListRowItem], selectedID: String?) {
            guard let tableView else {
                self.items = newItems
                self.currentSelectedID = selectedID
                return
            }

            let oldItems = self.items
            self.currentSelectedID = selectedID

            if oldItems == newItems {
                syncSelection(selectedID, in: tableView)
                return
            }

            // Fast path: same ordered IDs, update only modified rows in place without losing scroll position.
            if oldItems.count == newItems.count && zip(oldItems, newItems).allSatisfy({ $0.id == $1.id }) {
                var changedRows = IndexSet()
                var heightChangedRows = IndexSet()
                for idx in newItems.indices where oldItems[idx] != newItems[idx] {
                    changedRows.insert(idx)
                    if oldItems[idx].hasMetadataPills != newItems[idx].hasMetadataPills
                        || oldItems[idx].presentation.cleanSnippet != newItems[idx].presentation.cleanSnippet {
                        heightCache.removeValue(forKey: newItems[idx].id)
                        heightChangedRows.insert(idx)
                    }
                }
                self.items = newItems
                if !heightChangedRows.isEmpty {
                    NSAnimationContext.beginGrouping()
                    NSAnimationContext.current.duration = 0
                    tableView.noteHeightOfRows(withIndexesChanged: heightChangedRows)
                    NSAnimationContext.endGrouping()
                }
                for row in changedRows {
                    if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? EmailRowCellView {
                        cell.configure(
                            with: newItems[row],
                            isSelected: newItems[row].id == selectedID,
                            isHovered: row == tableView.hoveredRow,
                            allowHeaderAvatars: allowHeaderAvatars,
                            actions: actions
                        )
                    }
                }
                syncSelection(selectedID, in: tableView)
                return
            }

            // Incremental diff path for smooth insertions/removals (e.g. archive, trash, incoming sync batch)
            let oldIDs = oldItems.map(\.id)
            let newIDs = newItems.map(\.id)
            let diff = newIDs.difference(from: oldIDs)

            if !oldIDs.isEmpty && diff.count <= 80 {
                self.items = newItems
                for change in diff {
                    if case .remove(_, let id, _) = change {
                        heightCache.removeValue(forKey: id)
                    }
                }

                var removals = IndexSet()
                var insertions = IndexSet()
                for change in diff {
                    switch change {
                    case .remove(let offset, _, _): removals.insert(offset)
                    case .insert(let offset, _, _): insertions.insert(offset)
                    }
                }

                NSAnimationContext.beginGrouping()
                NSAnimationContext.current.duration = 0
                tableView.beginUpdates()
                if !removals.isEmpty {
                    tableView.removeRows(at: removals, withAnimation: [])
                }
                if !insertions.isEmpty {
                    tableView.insertRows(at: insertions, withAnimation: [])
                }
                tableView.endUpdates()
                NSAnimationContext.endGrouping()

                // Reconfigure any visible cells whose row content also updated
                let visibleRows = tableView.rows(in: tableView.visibleRect)
                if visibleRows.length > 0 {
                    for row in visibleRows.location..<(visibleRows.location + visibleRows.length) where row < newItems.count {
                        if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? EmailRowCellView {
                            cell.configure(
                                with: newItems[row],
                                isSelected: newItems[row].id == selectedID,
                                isHovered: row == tableView.hoveredRow,
                                allowHeaderAvatars: allowHeaderAvatars,
                                actions: actions
                            )
                        }
                    }
                }
                syncSelection(selectedID, in: tableView)
            } else {
                self.items = newItems
                heightCache.removeAll(keepingCapacity: true)
                tableView.reloadData()
                syncSelection(selectedID, in: tableView)
            }
        }

        private func syncSelection(_ selectedID: String?, in tableView: NSTableView) {
            isUpdatingSelection = true
            defer { isUpdatingSelection = false }

            let targetRow = selectedID.flatMap { id in items.firstIndex(where: { $0.id == id }) }
            let previousRow = tableView.selectedRow

            if let targetRow {
                if previousRow != targetRow {
                    tableView.selectRowIndexes(IndexSet(integer: targetRow), byExtendingSelection: false)
                }
            } else if previousRow != -1 {
                tableView.deselectAll(nil)
            }

            if previousRow >= 0 && previousRow < items.count && previousRow != targetRow,
               let oldCell = tableView.view(atColumn: 0, row: previousRow, makeIfNecessary: false) as? EmailRowCellView {
                oldCell.setSelectedState(false)
            }
            if let targetRow, targetRow < items.count,
               let newCell = tableView.view(atColumn: 0, row: targetRow, makeIfNecessary: false) as? EmailRowCellView {
                newCell.setSelectedState(true)
            }
        }

        // MARK: NSTableViewDataSource & NSTableViewDelegate

        func numberOfRows(in tableView: NSTableView) -> Int {
            items.count
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard row >= 0 && row < items.count else { return 90 }
            let item = items[row]
            // Group-by-date headers are a single compact label row (INB-09).
            if item.isGroupHeader { return 28 }
            let width = max(220, tableView.bounds.width > 0 ? tableView.bounds.width : (measuredWidth > 0 ? measuredWidth : 302))
            if abs(width - measuredWidth) > 1.0 {
                measuredWidth = width
                heightCache.removeAll(keepingCapacity: true)
            }
            if let cached = heightCache[item.id] {
                return cached
            }

            let textWidth = max(120, width - 68)
            let font = Self.snippetFont
            let oneLineHeight = ceil(font.ascender - font.descender + font.leading)
            let twoLineMax = oneLineHeight * 2.0 + 1.0

            let snippetHeight: CGFloat
            if item.presentation.cleanSnippet.isEmpty {
                snippetHeight = oneLineHeight
            } else {
                let rect = (item.presentation.cleanSnippet as NSString).boundingRect(
                    with: NSSize(width: textWidth, height: twoLineMax + 2),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [.font: font]
                )
                snippetHeight = min(twoLineMax, max(oneLineHeight, ceil(rect.height)))
            }

            let pillsHeight: CGFloat = item.hasMetadataPills ? 24 : 0
            let total = 10 + 17 + 4 + 17 + 4 + snippetHeight + pillsHeight + 10
            heightCache[item.id] = total
            return total
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0 && row < items.count else { return nil }
            let item = items[row]
            let cell = (tableView.makeView(withIdentifier: Self.cellIdentifier, owner: nil) as? EmailRowCellView)
                ?? EmailRowCellView(identifier: Self.cellIdentifier)
            let hoveredRow = (tableView as? InteractiveEmailTableView)?.hoveredRow ?? -1
            cell.configure(
                with: item,
                isSelected: item.id == currentSelectedID || (multiSelectedIDs?.contains(item.id) ?? false),
                isHovered: row == hoveredRow,
                allowHeaderAvatars: allowHeaderAvatars,
                actions: actions
            )
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isUpdatingSelection, let tableView else { return }
            let row = tableView.selectedRow
            let visibleRows = tableView.rows(in: tableView.visibleRect)
            let newSelectedID = (row >= 0 && row < items.count && !items[row].isGroupHeader) ? items[row].id : nil
            currentSelectedID = newSelectedID

            if visibleRows.length > 0 {
                for r in visibleRows.location..<(visibleRows.location + visibleRows.length) where r < items.count {
                    if let cell = tableView.view(atColumn: 0, row: r, makeIfNecessary: false) as? EmailRowCellView {
                        let id = items[r].id
                        cell.setSelectedState(r == row || (multiSelectedIDs?.contains(id) ?? false))
                    }
                }
            }

            if let newSelectedID {
                actions.onSelect(newSelectedID)
            }
        }

        // MARK: Context Menu

        func contextMenu(forRow row: Int) -> NSMenu? {
            guard row >= 0 && row < items.count, !items[row].isGroupHeader else { return nil }
            let item = items[row]
            let menu = NSMenu()

            // Bulk selection (INB-10): when rows are multi-selected, offer
            // bulk actions that apply to every selected message with
            // per-item failure reporting.
            if let multi = multiSelectedIDs, multi.count > 1, let applyBulk = actions.onBulkApply {
                let ids = Array(multi)
                menu.addItem(MenuActionItem(title: "Mark \(ids.count) Read") { applyBulk(ids, .markRead) })
                menu.addItem(MenuActionItem(title: "Flag \(ids.count)") { applyBulk(ids, .flag) })
                menu.addItem(MenuActionItem(title: "Archive \(ids.count)") { applyBulk(ids, .archive) })
                menu.addItem(MenuActionItem(title: "Move \(ids.count) to Trash") { applyBulk(ids, .trash) })
                menu.addItem(MenuActionItem(title: "Mute \(ids.count)") { applyBulk(ids, .mute) })
                return menu
            }

            let readItem = MenuActionItem(title: item.isUnread ? "Mark as Read" : "Mark as Unread") { [weak self] in
                self?.actions.onToggleUnread(item.id)
            }
            menu.addItem(readItem)

            let flagItem = MenuActionItem(title: item.isFlagged ? "Remove Flag" : "Flag") { [weak self] in
                self?.actions.onToggleFlag(item.id)
            }
            menu.addItem(flagItem)

            let replyItem = MenuActionItem(title: item.isToReply ? "Remove from To Reply" : "Mark To Reply") { [weak self] in
                self?.actions.onToggleToReply(item.id)
            }
            menu.addItem(replyItem)

            if let onTogglePin = actions.onTogglePin {
                let pinned = actions.isPinned?(item.id) ?? false
                menu.addItem(MenuActionItem(title: pinned ? "Unpin" : "Pin") { onTogglePin(item.id) })
            }
            if let onToggleWaiting = actions.onToggleWaiting {
                let waiting = actions.isWaiting?(item.id) ?? false
                menu.addItem(MenuActionItem(title: waiting ? "Remove from Waiting on Them" : "Waiting on Them") { onToggleWaiting(item.id) })
            }
            if let onToggleBulkSelect = actions.onToggleBulkSelect {
                let selected = actions.isBulkSelected?(item.id) ?? false
                menu.addItem(MenuActionItem(title: selected ? "Deselect" : "Select for Bulk Actions") { onToggleBulkSelect(item.id) })
            }

            let categoryMenuItem = NSMenuItem(title: "Category", action: nil, keyEquivalent: "")
            let categorySubmenu = NSMenu()
            for cat in ["primary", "updates", "promotions"] {
                let entry = MenuActionItem(title: cat.capitalized) { [weak self] in
                    self?.actions.onSetCategory(cat, item.id)
                }
                if item.currentCategory.caseInsensitiveCompare(cat) == .orderedSame {
                    entry.state = .on
                }
                categorySubmenu.addItem(entry)
            }
            categoryMenuItem.submenu = categorySubmenu
            menu.addItem(categoryMenuItem)

            if !availableTags.isEmpty {
                let tagsMenuItem = NSMenuItem(title: "Tags", action: nil, keyEquivalent: "")
                let tagsSubmenu = NSMenu()
                for tag in availableTags {
                    let active = item.tags.contains { $0.id == tag.id }
                    let entry = MenuActionItem(title: active ? "✓ \(tag.name)" : tag.name) { [weak self] in
                        self?.actions.onToggleTag(tag, item.id)
                    }
                    tagsSubmenu.addItem(entry)
                }
                tagsMenuItem.submenu = tagsSubmenu
                menu.addItem(tagsMenuItem)
            }

            menu.addItem(.separator())

            menu.addItem(MenuActionItem(title: "Archive") { [weak self] in
                self?.actions.onArchive(item.id)
            })
            menu.addItem(MenuActionItem(title: "Move to Trash") { [weak self] in
                self?.actions.onTrash(item.id)
            })

            return menu
        }
    }
}

// MARK: - Interactive TableView & Menu Action Helper

final class InteractiveEmailTableView: NSTableView {
    var menuProvider: ((Int) -> NSMenu?)?
    var onWidthChanged: ((CGFloat) -> Void)?
    private(set) var hoveredRow: Int = -1
    private var lastReportedWidth: CGFloat = 0
    private var hoverTrackingArea: NSTrackingArea?
    private var isLiveScrolling = false
    private var scrollStartObserver: NSObjectProtocol?
    private var scrollEndObserver: NSObjectProtocol?

    isolated deinit {
        if let scrollStartObserver { NotificationCenter.default.removeObserver(scrollStartObserver) }
        if let scrollEndObserver { NotificationCenter.default.removeObserver(scrollEndObserver) }
    }

    func attachScrollObserver(to scrollView: NSScrollView) {
        if let scrollStartObserver { NotificationCenter.default.removeObserver(scrollStartObserver) }
        if let scrollEndObserver { NotificationCenter.default.removeObserver(scrollEndObserver) }

        scrollStartObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.willStartLiveScrollNotification,
            object: scrollView,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isLiveScrolling = true
                self?.setHoveredRow(-1)
            }
        }
        scrollEndObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.didEndLiveScrollNotification,
            object: scrollView,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isLiveScrolling = false
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: visibleRect,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isLiveScrolling else { return }
        let point = convert(event.locationInWindow, from: nil)
        setHoveredRow(row(at: point))
    }

    override func mouseMoved(with event: NSEvent) {
        guard !isLiveScrolling else { return }
        let point = convert(event.locationInWindow, from: nil)
        setHoveredRow(row(at: point))
    }

    override func mouseExited(with event: NSEvent) {
        setHoveredRow(-1)
    }

    private func setHoveredRow(_ newRow: Int) {
        guard hoveredRow != newRow else { return }
        let oldRow = hoveredRow
        hoveredRow = newRow
        if oldRow >= 0 && oldRow < numberOfRows,
           let oldCell = view(atColumn: 0, row: oldRow, makeIfNecessary: false) as? EmailRowCellView {
            oldCell.setHovered(false)
        }
        if newRow >= 0 && newRow < numberOfRows,
           let newCell = view(atColumn: 0, row: newRow, makeIfNecessary: false) as? EmailRowCellView {
            newCell.setHovered(true)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if abs(newSize.width - lastReportedWidth) > 1.0 {
            lastReportedWidth = newSize.width
            onWidthChanged?(newSize.width)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        guard row >= 0 else { return nil }
        return menuProvider?(row)
    }
}

private final class MenuActionItem: NSMenuItem {
    private var handler: (() -> Void)?

    convenience init(title: String, handler: @escaping () -> Void) {
        self.init(title: title, action: #selector(invokeHandler), keyEquivalent: "")
        self.target = self
        self.handler = handler
    }

    @objc private func invokeHandler() {
        handler?()
    }
}

// MARK: - Recycled AppKit Cell View

private final class EmailRowCellView: NSTableCellView {
    private let cardBackground = NSView()
    private let avatarCircle = NSView()
    private let avatarGradient = CAGradientLayer()
    private let avatarImageView = NSImageView()
    private let avatarInitials = NSTextField(labelWithString: "")
    private let unreadDot = NSView()

    private let senderLabel = NSTextField(labelWithString: "")
    private let verifiedBadge = NSImageView()
    private let dateLabel = NSTextField(labelWithString: "")

    private let flagIcon = NSImageView()
    private let replyIcon = NSImageView()
    private let subjectLabel = NSTextField(labelWithString: "")
    private let paperclipIcon = NSImageView()

    private let snippetLabel = NSTextField(wrappingLabelWithString: "")

    private let pillsContainer = NSView()
    private var pillViews: [RowPillView] = []

    private let hoverPill = NSView()
    private let hoverFlagButton = NSButton()
    private let hoverArchiveButton = NSButton()
    private let hoverTrashButton = NSButton()

    private var currentItem: EmailListRowItem?
    private var actions: EmailListActions?
    private var isSelectedState = false
    private var isHovered = false
    private var avatarLoadTask: Task<Void, Never>?

    private static let verifiedSymbol = NSImage(systemSymbolName: "checkmark.seal.fill", accessibilityDescription: "Verified")
    private static let warningSymbol = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Auth Warning")
    private static let flagFilledSymbol = NSImage(systemSymbolName: "flag.fill", accessibilityDescription: "Flagged")
    private static let flagOutlineSymbol = NSImage(systemSymbolName: "flag", accessibilityDescription: "Flag")
    private static let replySymbol = NSImage(systemSymbolName: "arrowshape.turn.up.left.fill", accessibilityDescription: "To Reply")
    private static let paperclipSymbol = NSImage(systemSymbolName: "paperclip", accessibilityDescription: "Attachments")
    private static let archiveSymbol = NSImage(systemSymbolName: "archivebox", accessibilityDescription: "Archive")
    private static let trashSymbol = NSImage(systemSymbolName: "trash", accessibilityDescription: "Move to Trash")

    private static let initialsFont: NSFont = {
        let base = NSFont.systemFont(ofSize: 14.5, weight: .semibold)
        if let desc = base.fontDescriptor.withDesign(.rounded) {
            return NSFont(descriptor: desc, size: 14.5) ?? base
        }
        return base
    }()
    private static let senderUnreadFont = NSFont.systemFont(ofSize: 13, weight: .bold)
    private static let senderReadFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let dateUnreadFont = NSFont.systemFont(ofSize: 10, weight: .semibold)
    private static let dateReadFont = NSFont.systemFont(ofSize: 10, weight: .regular)
    private static let subjectUnreadFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static let subjectReadFont = NSFont.systemFont(ofSize: 13, weight: .regular)
    private static let snippetFont = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)

    private static let avatarPalettes: [[NSColor]] = [
        [NSColor(srgbRed: 0.23, green: 0.51, blue: 0.96, alpha: 1), NSColor(srgbRed: 0.14, green: 0.34, blue: 0.80, alpha: 1)],
        [NSColor(srgbRed: 0.16, green: 0.72, blue: 0.56, alpha: 1), NSColor(srgbRed: 0.08, green: 0.52, blue: 0.44, alpha: 1)],
        [NSColor(srgbRed: 0.55, green: 0.36, blue: 0.96, alpha: 1), NSColor(srgbRed: 0.38, green: 0.22, blue: 0.78, alpha: 1)],
        [NSColor(srgbRed: 0.94, green: 0.44, blue: 0.30, alpha: 1), NSColor(srgbRed: 0.78, green: 0.25, blue: 0.22, alpha: 1)],
        [NSColor(srgbRed: 0.93, green: 0.62, blue: 0.18, alpha: 1), NSColor(srgbRed: 0.80, green: 0.42, blue: 0.10, alpha: 1)],
        [NSColor(srgbRed: 0.18, green: 0.68, blue: 0.84, alpha: 1), NSColor(srgbRed: 0.11, green: 0.46, blue: 0.68, alpha: 1)],
        [NSColor(srgbRed: 0.86, green: 0.32, blue: 0.62, alpha: 1), NSColor(srgbRed: 0.64, green: 0.18, blue: 0.48, alpha: 1)]
    ]

    override var isFlipped: Bool { true }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        wantsLayer = true

        cardBackground.wantsLayer = true
        cardBackground.layer?.cornerRadius = 14
        cardBackground.layer?.cornerCurve = .continuous
        addSubview(cardBackground)

        avatarCircle.wantsLayer = true
        avatarCircle.layer?.cornerRadius = 19
        avatarCircle.layer?.masksToBounds = true
        avatarCircle.layer?.borderWidth = 1.2
        avatarGradient.startPoint = CGPoint(x: 0, y: 0)
        avatarGradient.endPoint = CGPoint(x: 1, y: 1)
        avatarCircle.layer?.addSublayer(avatarGradient)
        addSubview(avatarCircle)

        avatarImageView.imageScaling = .scaleProportionallyUpOrDown
        avatarImageView.isHidden = true
        avatarCircle.addSubview(avatarImageView)

        avatarInitials.font = Self.initialsFont
        avatarInitials.textColor = .white
        avatarInitials.alignment = .center
        avatarInitials.lineBreakMode = .byClipping
        avatarCircle.addSubview(avatarInitials)

        unreadDot.wantsLayer = true
        unreadDot.layer?.cornerRadius = 4.75
        unreadDot.layer?.borderWidth = 1.5
        addSubview(unreadDot)

        senderLabel.lineBreakMode = .byTruncatingTail
        senderLabel.maximumNumberOfLines = 1
        senderLabel.cell?.truncatesLastVisibleLine = true
        addSubview(senderLabel)

        verifiedBadge.imageScaling = .scaleProportionallyDown
        addSubview(verifiedBadge)

        dateLabel.alignment = .right
        dateLabel.lineBreakMode = .byClipping
        dateLabel.maximumNumberOfLines = 1
        addSubview(dateLabel)

        flagIcon.image = Self.flagFilledSymbol
        flagIcon.contentTintColor = .systemOrange
        flagIcon.imageScaling = .scaleProportionallyDown
        addSubview(flagIcon)

        replyIcon.image = Self.replySymbol
        replyIcon.contentTintColor = .controlAccentColor
        replyIcon.imageScaling = .scaleProportionallyDown
        addSubview(replyIcon)

        subjectLabel.lineBreakMode = .byTruncatingTail
        subjectLabel.maximumNumberOfLines = 1
        subjectLabel.cell?.truncatesLastVisibleLine = true
        addSubview(subjectLabel)

        paperclipIcon.image = Self.paperclipSymbol
        paperclipIcon.contentTintColor = .secondaryLabelColor
        paperclipIcon.imageScaling = .scaleProportionallyDown
        addSubview(paperclipIcon)

        snippetLabel.font = Self.snippetFont
        snippetLabel.textColor = .secondaryLabelColor
        snippetLabel.lineBreakMode = .byTruncatingTail
        snippetLabel.maximumNumberOfLines = 2
        snippetLabel.cell?.truncatesLastVisibleLine = true
        addSubview(snippetLabel)

        pillsContainer.wantsLayer = true
        addSubview(pillsContainer)

        hoverPill.wantsLayer = true
        hoverPill.layer?.cornerRadius = 11
        hoverPill.layer?.cornerCurve = .continuous
        hoverPill.layer?.borderWidth = 0.5
        hoverPill.isHidden = true
        addSubview(hoverPill)

        configureHoverButton(hoverFlagButton, image: Self.flagOutlineSymbol, action: #selector(handleToggleFlag), title: "Flag")
        configureHoverButton(hoverArchiveButton, image: Self.archiveSymbol, action: #selector(handleArchive), title: "Archive")
        configureHoverButton(hoverTrashButton, image: Self.trashSymbol, action: #selector(handleTrash), title: "Trash")
        hoverPill.addSubview(hoverFlagButton)
        hoverPill.addSubview(hoverArchiveButton)
        hoverPill.addSubview(hoverTrashButton)
    }

    private func configureHoverButton(_ button: NSButton, image: NSImage?, action: Selector, title: String) {
        button.bezelStyle = .regularSquare
        button.isBordered = false
        button.image = image
        button.imageScaling = .scaleProportionallyDown
        button.target = self
        button.action = action
        // UX-05: VoiceOver needs a name; the image alone is unlabeled.
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.setAccessibilityLabel(title)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        avatarLoadTask?.cancel()
        avatarLoadTask = nil
        avatarImageView.image = nil
        avatarImageView.isHidden = true
        avatarInitials.isHidden = false
        isHovered = false
        hoverPill.isHidden = true
        dateLabel.isHidden = false
        currentItem = nil
        actions = nil
    }

    func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        hoverPill.isHidden = !hovered
        dateLabel.isHidden = hovered
        updateCardAppearance()
        needsLayout = true
    }

    func setSelectedState(_ selected: Bool) {
        guard isSelectedState != selected else { return }
        isSelectedState = selected
        updateCardAppearance()
    }

    /// Header-row mode for group-by-date sections (INB-09): hide the message
    /// card controls and show a plain section label instead.
    private func configureAsGroupHeader(_ title: String) {
        avatarLoadTask?.cancel()
        avatarLoadTask = nil
        avatarImageView.isHidden = true
        avatarInitials.isHidden = true
        unreadDot.isHidden = true
        senderLabel.stringValue = ""
        dateLabel.isHidden = true
        subjectLabel.stringValue = ""
        snippetLabel.stringValue = ""
        paperclipIcon.isHidden = true
        verifiedBadge.isHidden = true
        flagIcon.isHidden = true
        replyIcon.isHidden = true
        hoverPill.isHidden = true
        pillsContainer.isHidden = true
        cardBackground.layer?.backgroundColor = nil
        cardBackground.layer?.borderWidth = 0

        snippetLabel.stringValue = title
        snippetLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        snippetLabel.textColor = .secondaryLabelColor
        snippetLabel.isHidden = false
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateCardAppearance()
        updateAvatarColors()
    }

    func configure(with item: EmailListRowItem, isSelected: Bool, isHovered: Bool = false, allowHeaderAvatars: Bool, actions: EmailListActions) {
        self.currentItem = item
        self.isSelectedState = isSelected
        self.isHovered = isHovered
        self.actions = actions

        // Date-section header rows (INB-09): render the label and hide the
        // message-card controls entirely.
        if let headerTitle = item.groupHeader {
            configureAsGroupHeader(headerTitle)
            return
        }

        avatarLoadTask?.cancel()
        avatarLoadTask = nil
        avatarInitials.stringValue = item.presentation.senderInitials
        unreadDot.isHidden = !item.isUnread
        // UX-05: expose the whole row to VoiceOver as one readable element.
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(item.presentation.senderAddress). \(item.subject).\(item.isUnread ? " Unread." : "")")
        // Selection state is conveyed by the table row's own accessibility
        // status; AppKit has no traits OptionSet to mirror SwiftUI's.

        let effectiveAvatarSource = item.presentation.avatarSource
            ?? LocalMailStore.shared.senderRecord(for: item.presentation.senderAddress, accountID: item.accountID)?.resolvedAvatarSource

        if let cachedImg = SenderAvatarCache.shared.cachedImage(for: effectiveAvatarSource) {
            applyAvatarImage(cachedImg, isSVG: effectiveAvatarSource?.isSVG == true)
        } else {
            applyAvatarImage(nil, isSVG: false)
            if SenderAvatarCache.shared.shouldAttemptLoad(
                for: effectiveAvatarSource,
                allowRemoteFetch: allowHeaderAvatars,
                senderAddress: item.presentation.senderAddress,
                accountID: item.accountID
            ) {
                let targetID = item.id
                let senderAddress = item.presentation.senderAddress
                let accountID = item.accountID
                avatarLoadTask = Task { @MainActor [weak self] in
                    let loaded = await SenderAvatarCache.shared.loadIfNeeded(
                        for: effectiveAvatarSource,
                        allowRemoteFetch: allowHeaderAvatars,
                        senderAddress: senderAddress,
                        accountID: accountID
                    )
                    guard !Task.isCancelled, let self, self.currentItem?.id == targetID else { return }
                    self.applyAvatarImage(loaded, isSVG: effectiveAvatarSource?.isSVG == true)
                    self.updateAvatarColors()
                }
            }
        }

        senderLabel.stringValue = item.presentation.senderDisplayName
        senderLabel.font = item.isUnread ? Self.senderUnreadFont : Self.senderReadFont

        if item.presentation.isVerifiedSender {
            verifiedBadge.image = Self.verifiedSymbol
            verifiedBadge.contentTintColor = .systemBlue
            verifiedBadge.isHidden = false
        } else if item.presentation.hasAuthenticationFailure {
            verifiedBadge.image = Self.warningSymbol
            verifiedBadge.contentTintColor = .systemOrange
            verifiedBadge.isHidden = false
        } else {
            verifiedBadge.isHidden = true
        }

        dateLabel.stringValue = item.presentation.formattedDate
        dateLabel.font = item.isUnread ? Self.dateUnreadFont : Self.dateReadFont
        dateLabel.textColor = item.isUnread ? .controlAccentColor : .secondaryLabelColor
        dateLabel.isHidden = isHovered
        hoverPill.isHidden = !isHovered

        flagIcon.isHidden = !item.isFlagged
        replyIcon.isHidden = !item.isToReply
        subjectLabel.stringValue = item.subject
        subjectLabel.font = item.isUnread ? Self.subjectUnreadFont : Self.subjectReadFont
        paperclipIcon.isHidden = item.presentation.attachmentCount == 0

        snippetLabel.stringValue = item.presentation.cleanSnippet

        hoverFlagButton.image = item.isFlagged ? Self.flagFilledSymbol : Self.flagOutlineSymbol
        hoverFlagButton.contentTintColor = item.isFlagged ? .systemOrange : .secondaryLabelColor
        hoverArchiveButton.contentTintColor = .labelColor
        hoverTrashButton.contentTintColor = .labelColor

        rebuildPills(for: item)
        updateAvatarColors()
        updateCardAppearance()
        needsLayout = true
    }

    private func rebuildPills(for item: EmailListRowItem) {
        pillsContainer.isHidden = !item.hasMetadataPills
        guard item.hasMetadataPills else {
            for pill in pillViews { pill.isHidden = true }
            return
        }

        var specs: [RowPillSpec] = []
        if let accountLabel = item.accountLabel {
            specs.append(.account(label: accountLabel, dotColor: item.accountTint.nsColor))
        }
        for tag in item.tags.prefix(3) {
            let color = NSColor(
                srgbRed: CGFloat((tag.colorRGB >> 16) & 255) / 255.0,
                green: CGFloat((tag.colorRGB >> 8) & 255) / 255.0,
                blue: CGFloat(tag.colorRGB & 255) / 255.0,
                alpha: 1.0
            )
            specs.append(.tag(name: tag.name, color: color))
        }
        if item.presentation.trackerCount > 0 {
            specs.append(.tracker(count: item.presentation.trackerCount))
        }
        if item.presentation.hasUnsubscribeOption {
            specs.append(.list)
        }
        if let firstName = item.presentation.firstAttachmentName {
            let text = item.presentation.attachmentCount > 1
                ? "\(firstName) +\(item.presentation.attachmentCount - 1)"
                : firstName
            specs.append(.attachment(text: text))
        }

        while pillViews.count < specs.count {
            let pill = RowPillView()
            pillViews.append(pill)
            pillsContainer.addSubview(pill)
        }
        for (idx, pill) in pillViews.enumerated() {
            if idx < specs.count {
                pill.configure(specs[idx])
                pill.isHidden = false
            } else {
                pill.isHidden = true
            }
        }
    }

    private func applyAvatarImage(_ image: NSImage?, isSVG: Bool) {
        if let image {
            avatarImageView.image = image
            avatarImageView.imageScaling = isSVG ? .scaleProportionallyDown : .scaleProportionallyUpOrDown
            avatarImageView.isHidden = false
            avatarInitials.isHidden = true
            avatarGradient.isHidden = true
            avatarCircle.layer?.backgroundColor = NSColor.white.cgColor
        } else {
            avatarImageView.image = nil
            avatarImageView.isHidden = true
            avatarInitials.isHidden = false
            avatarGradient.isHidden = false
        }
        needsLayout = true
    }

    private func gradientColors(for item: EmailListRowItem) -> [NSColor] {
        let seedString = (item.presentation.senderAddress.isEmpty ? item.presentation.senderDisplayName : item.presentation.senderAddress).lowercased()
        var hash: UInt64 = 5381
        for byte in seedString.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return Self.avatarPalettes[Int(hash % UInt64(Self.avatarPalettes.count))]
    }

    private func updateAvatarColors() {
        guard let item = currentItem else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let showAccountRing = item.accountLabel != nil
            let tint = item.accountTint.nsColor
            if avatarImageView.isHidden {
                let colors = gradientColors(for: item)
                avatarGradient.colors = colors.map(\.cgColor)
                avatarCircle.layer?.backgroundColor = NSColor.clear.cgColor
                avatarCircle.layer?.borderColor = (showAccountRing ? tint : NSColor.white.withAlphaComponent(0.38)).cgColor
                avatarCircle.layer?.borderWidth = showAccountRing ? 1.8 : 1.0
            } else {
                avatarCircle.layer?.backgroundColor = NSColor.white.cgColor
                avatarCircle.layer?.borderColor = (showAccountRing ? tint.withAlphaComponent(0.75) : NSColor.labelColor.withAlphaComponent(0.14)).cgColor
                avatarCircle.layer?.borderWidth = showAccountRing ? 1.8 : 1.0
            }
            unreadDot.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            unreadDot.layer?.borderColor = NSColor.windowBackgroundColor.cgColor
        }
    }

    private func updateCardAppearance() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isSelectedState {
                cardBackground.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
                cardBackground.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.35).cgColor
                cardBackground.layer?.borderWidth = 1.0
            } else if isHovered {
                cardBackground.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.055).cgColor
                cardBackground.layer?.borderWidth = 0
            } else {
                cardBackground.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.02).cgColor
                cardBackground.layer?.borderWidth = 0
            }
            hoverPill.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.92).cgColor
            hoverPill.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
        }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        guard w > 40, h > 40 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        cardBackground.frame = bounds
        avatarCircle.frame = CGRect(x: 10, y: 10, width: 38, height: 38)
        avatarGradient.frame = avatarCircle.bounds
        let imgInset: CGFloat = (currentItem?.presentation.avatarSource?.isSVG == true && !avatarImageView.isHidden) ? 5.3 : 0
        avatarImageView.frame = avatarCircle.bounds.insetBy(dx: imgInset, dy: imgInset)
        avatarInitials.frame = CGRect(x: 1, y: 10, width: 36, height: 18)
        unreadDot.frame = CGRect(x: 8, y: 8, width: 9.5, height: 9.5)

        let rightX: CGFloat = 58
        let trailingPad: CGFloat = 10
        let contentMaxX = w - trailingPad

        // Hover pill (top right)
        let pillWidth: CGFloat = 74
        let pillHeight: CGFloat = 22
        hoverPill.frame = CGRect(x: w - 8 - pillWidth, y: 8, width: pillWidth, height: pillHeight)
        hoverFlagButton.frame = CGRect(x: 6, y: 2, width: 18, height: 18)
        hoverArchiveButton.frame = CGRect(x: 28, y: 2, width: 18, height: 18)
        hoverTrashButton.frame = CGRect(x: 50, y: 2, width: 18, height: 18)

        // Row 1: Sender + Badge + Date
        let dateSize = dateLabel.intrinsicContentSize
        let reservedRight: CGFloat = isHovered ? (pillWidth + 6) : (dateSize.width + 6)
        if !isHovered {
            dateLabel.frame = CGRect(x: contentMaxX - dateSize.width, y: 12, width: dateSize.width, height: 14)
        }
        let badgeWidth: CGFloat = verifiedBadge.isHidden ? 0 : 15
        let senderMaxWidth = max(40, contentMaxX - rightX - reservedRight - badgeWidth)
        let senderNaturalWidth = min(senderMaxWidth, senderLabel.intrinsicContentSize.width)
        senderLabel.frame = CGRect(x: rightX, y: 10, width: senderNaturalWidth, height: 17)
        if !verifiedBadge.isHidden {
            verifiedBadge.frame = CGRect(x: rightX + senderNaturalWidth + 4, y: 12, width: 11, height: 11)
        }

        // Row 2: Flag/Reply + Subject + Paperclip
        var row2X = rightX
        if !flagIcon.isHidden {
            flagIcon.frame = CGRect(x: row2X, y: 34, width: 11, height: 11)
            row2X += 15
        }
        if !replyIcon.isHidden {
            replyIcon.frame = CGRect(x: row2X, y: 34, width: 11, height: 11)
            row2X += 15
        }
        let clipSpace: CGFloat = paperclipIcon.isHidden ? 0 : 16
        if !paperclipIcon.isHidden {
            paperclipIcon.frame = CGRect(x: contentMaxX - 11, y: 34, width: 11, height: 11)
        }
        subjectLabel.frame = CGRect(x: row2X, y: 31, width: max(30, contentMaxX - row2X - clipSpace), height: 17)

        // Row 3 & 4: Snippet + optional pills
        let hasPills = !pillsContainer.isHidden
        let pillsRowHeight: CGFloat = hasPills ? 18 : 0
        let pillsTopGap: CGFloat = hasPills ? 6 : 0
        let snippetHeight = max(14, h - 52 - trailingPad - pillsRowHeight - pillsTopGap)
        snippetLabel.frame = CGRect(x: rightX, y: 52, width: max(40, contentMaxX - rightX), height: snippetHeight)

        if hasPills {
            let pillsY = h - trailingPad - pillsRowHeight
            pillsContainer.frame = CGRect(x: rightX, y: pillsY, width: max(40, contentMaxX - rightX), height: pillsRowHeight)
            var pillX: CGFloat = 0
            let maxPillX = pillsContainer.bounds.width
            for pill in pillViews where !pill.isHidden {
                let desired = pill.preferredSize(maxWidth: max(24, maxPillX - pillX))
                if pillX > 0 && pillX + desired.width > maxPillX {
                    pill.isHidden = true
                    pill.frame = .zero
                    continue
                }
                pill.frame = CGRect(x: pillX, y: 0, width: min(desired.width, maxPillX - pillX), height: pillsRowHeight)
                pillX += pill.frame.width + 6
            }
        }
    }

    @objc private func handleToggleFlag() {
        guard let id = currentItem?.id else { return }
        actions?.onToggleFlag(id)
    }

    @objc private func handleArchive() {
        guard let id = currentItem?.id else { return }
        actions?.onArchive(id)
    }

    @objc private func handleTrash() {
        guard let id = currentItem?.id else { return }
        actions?.onTrash(id)
    }
}

// MARK: - Lightweight Pill Subview

private enum RowPillSpec {
    case account(label: String, dotColor: NSColor)
    case tag(name: String, color: NSColor)
    case tracker(count: Int)
    case list
    case attachment(text: String)
}

private final class RowPillView: NSView {
    private let dotView = NSView()
    private let iconView = NSImageView()
    private let textLabel = NSTextField(labelWithString: "")
    private var bgColor: NSColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.15)

    private static let pillFont = NSFont.systemFont(ofSize: 10, weight: .regular)
    private static let tagFont = NSFont.systemFont(ofSize: 10, weight: .medium)
    private static let trackerSymbol = NSImage(systemSymbolName: "shield.checkered", accessibilityDescription: nil)
    private static let docSymbol = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 9

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 2.5
        addSubview(dotView)

        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)

        textLabel.lineBreakMode = .byTruncatingTail
        textLabel.maximumNumberOfLines = 1
        textLabel.cell?.truncatesLastVisibleLine = true
        addSubview(textLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = bgColor.cgColor
        }
        CATransaction.commit()
    }

    func configure(_ spec: RowPillSpec) {
        dotView.isHidden = true
        iconView.isHidden = true

        switch spec {
        case .account(let label, let dotColor):
            dotView.isHidden = false
            dotView.layer?.backgroundColor = dotColor.cgColor
            textLabel.stringValue = label
            textLabel.font = Self.pillFont
            textLabel.textColor = .secondaryLabelColor
            bgColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.28)
        case .tag(let name, let color):
            textLabel.stringValue = name
            textLabel.font = Self.tagFont
            textLabel.textColor = .labelColor
            bgColor = color.withAlphaComponent(0.18)
        case .tracker(let count):
            iconView.isHidden = false
            iconView.image = Self.trackerSymbol
            iconView.contentTintColor = .systemTeal
            textLabel.stringValue = "\(count)"
            textLabel.font = Self.pillFont
            textLabel.textColor = .systemTeal
            bgColor = NSColor.systemTeal.withAlphaComponent(0.12)
        case .list:
            textLabel.stringValue = "List"
            textLabel.font = Self.pillFont
            textLabel.textColor = .secondaryLabelColor
            bgColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.28)
        case .attachment(let text):
            iconView.isHidden = false
            iconView.image = Self.docSymbol
            iconView.contentTintColor = .secondaryLabelColor
            textLabel.stringValue = text
            textLabel.font = Self.pillFont
            textLabel.textColor = .secondaryLabelColor
            bgColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.28)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = bgColor.cgColor
        }
        CATransaction.commit()
        needsLayout = true
    }

    func preferredSize(maxWidth: CGFloat) -> CGSize {
        let labelWidth = ceil(textLabel.intrinsicContentSize.width)
        let prefixWidth: CGFloat = !dotView.isHidden ? 9 : (!iconView.isHidden ? 13 : 0)
        let desired = 12 + prefixWidth + labelWidth
        return CGSize(width: min(maxWidth, max(24, desired)), height: 18)
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        var x: CGFloat = 6
        if !dotView.isHidden {
            dotView.frame = CGRect(x: x, y: 6.5, width: 5, height: 5)
            x += 9
        } else if !iconView.isHidden {
            iconView.frame = CGRect(x: x, y: 4, width: 10, height: 10)
            x += 13
        }
        textLabel.frame = CGRect(x: x, y: 2.5, width: max(8, w - x - 6), height: 13)
    }
}
