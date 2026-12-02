import Foundation
import MailCore
import Testing

/// Phase 4.1/4.2/4.3 pure logic: dock-badge reconciliation, deep-link
/// routing, outbound-path catalog invariants, keyboard shortcut presets.
@Suite("Phase 4 — Native surfaces & security logic")
struct Phase4NativeLogicTests {

    // MARK: Dock badge (SYS-02)

    @Test("Dock badge reconciles unread counts: positive shows digits, zero and negative clear")
    func dockBadgeLabel() {
        #expect(DockBadgePolicy.badgeLabel(unreadCount: 0) == nil)
        #expect(DockBadgePolicy.badgeLabel(unreadCount: -3) == nil)
        #expect(DockBadgePolicy.badgeLabel(unreadCount: 1) == "1")
        #expect(DockBadgePolicy.badgeLabel(unreadCount: 12_345) == "12345")
    }

    @Test("Unread reconciliation clamps negatives and tolerates missing contributions")
    func reconciledUnreadCount() {
        #expect(DockBadgePolicy.reconciledUnreadCount(contributions: []) == 0)
        #expect(DockBadgePolicy.reconciledUnreadCount(contributions: [2, nil, 5]) == 7)
        #expect(DockBadgePolicy.reconciledUnreadCount(contributions: [4, -9, 1]) == 5)
        #expect(DockBadgePolicy.reconciledUnreadCount(contributions: [nil, -1]) == 0)
    }

    // MARK: Deep links (SYS-03)

    @Test("Deep links parse thread, compose, and settings routes")
    func parseDeepLinks() {
        #expect(
            MacMailDeepLink.parse(URL(string: "macmail://thread?id=acc1%3A42&account=acc1")!)
                == .thread(id: "acc1:42", accountID: "acc1")
        )
        #expect(
            MacMailDeepLink.parse(URL(string: "macmail://thread?id=abc")!)
                == .thread(id: "abc", accountID: nil)
        )
        #expect(MacMailDeepLink.parse(URL(string: "macmail://compose?account=acc2")!) == .compose(accountID: "acc2"))
        #expect(MacMailDeepLink.parse(URL(string: "macmail://compose")!) == .compose(accountID: nil))
        #expect(MacMailDeepLink.parse(URL(string: "macmail://settings")!) == .settings)
    }

    @Test("Deep links reject foreign schemes, bad hosts, and empty thread ids")
    func rejectMalformedDeepLinks() {
        #expect(MacMailDeepLink.parse(URL(string: "https://thread?id=x")!) == nil)
        #expect(MacMailDeepLink.parse(URL(string: "macmail://unknown")!) == nil)
        #expect(MacMailDeepLink.parse(URL(string: "macmail://thread?account=acc1")!) == nil)
        #expect(MacMailDeepLink.parse(URL(string: "macmail://thread?id=")!) == nil)
    }

    @Test("Deep links round-trip through render and reparse")
    func deepLinkRoundTrip() {
        let links: [MacMailDeepLink] = [
            .thread(id: "acc1:42", accountID: "acc1"),
            .thread(id: "solo", accountID: nil),
            .compose(accountID: "acc2"),
            .compose(accountID: nil),
            .settings,
        ]
        for link in links {
            #expect(MacMailDeepLink.parse(link.url) == link, "round-trip failed for \(link)")
        }
    }

    // MARK: Outbound path catalog (SEC-09)

    @Test("Outbound catalog covers every app network category and is unique")
    func outboundCatalogIsCompleteAndUnique() {
        let ids = OutboundPathCatalog.all.map(\.id)
        #expect(ids.count == Set(ids).count)
        // Connection surfaces from MailConnection.swift + remote images from
        // HTMLMessageView. If a new outbound category is added to the app,
        // this list and the dashboard must grow with it.
        #expect(Set(ids) == ["imap", "smtp", "graph", "oauth", "unsubscribe", "remote-images", "provider-search"])
        #expect(OutboundPathCatalog.all.contains { $0.id == "imap" && $0.carriesMailboxContent })
    }

    // MARK: Keyboard shortcut presets (UX-02)

    @Test("Shortcut presets cover every action exactly once and differ on new-message")
    func shortcutPresets() {
        for preset in KeyboardShortcutPreset.allCases {
            let actions = preset.bindings.map(\.action)
            #expect(actions.count == Set(actions).count, "\(preset) has duplicate actions")
            #expect(Set(actions) == Set(ShortcutBinding.Action.allCases), "\(preset) is missing actions")
        }
        let apple = KeyboardShortcutPreset.appleMail.bindings.first { $0.action == .newMessage }
        let gmail = KeyboardShortcutPreset.gmail.bindings.first { $0.action == .newMessage }
        #expect(apple?.key != gmail?.key)
        #expect(apple?.needsCommand == true)
        #expect(gmail?.needsCommand == false)
    }
}
