# Survey verification — Phase 0.2 findings

Resolves the `[unverified]` items from the codebase survey (research artifact
`art_3NHwcoQp` §7) against the source at commit `051a45c`. Verification method:
direct source inspection on the repo plus compile-level validation via the new
GitHub Actions macOS CI workflow (`.github/workflows/ci.yml`, added in this
phase). Runtime behaviors that require a live IMAP server, a signed app bundle,
or entitlement-bearing processes could not be exercised from CI and are flagged
below with the spec phase that owns them.

## Findings

### 1. Do flag/archive/trash mutations reach IMAP? — **No. Confirmed defect.**

All six mutation methods on `LinkedAccounts`
(`MacMail/Features/Accounts/MailConnection.swift:308–397` — `markForReply`,
`setArchived`, `setTrashed`, `setSnoozed`, `setFlagged`, `setUnread`) write only
to two local sinks: `UserDefaults` override sets and the local SQLite database
(via `MailDatabase` actor calls, wrapped in fire-and-forget `Task { try? … }`).
A repo-wide search for IMAP flag/store/move operations (`\Flagged`, `\Seen`,
`\Deleted`, `storeFlags`, `moveMessage`, `copyMessage`, `expunge`) found **zero**
call sites in the app or either package. The only `IMAPServer` usage is
`openInbox(_:secret:)` (`MailConnection.swift:524`) for fetch-side syncing.

Consequence: archive/trash/flag/read state exists locally only and silently
diverges from the server; a resync or another client disagrees with what the
user sees. The `try?` wrappers also swallow storage failures (survey §4
anti-pattern).

**Follow-up item → spec Phase 1 (deliverable 1.2, INB-07):** route mutations
through SwiftMail IMAP (`UID STORE` flags, `MOVE`/archive, `\Deleted`+expunge
for trash) with local-first apply and server reconciliation, replacing the
`try?` swallowing. Not package-testable without a live server harness; Phase 1
should pair the implementation with a protocol-level fake test.

### 2. Is reply-all present? — **No. Confirmed gap.**

No `replyAll`/`Reply All` symbol exists anywhere in the app target. Reply flows
 funnel through `ComposeStore.newMessage(for:forward:replyText:account:…)`
(`MacMail/Features/Compose/ComposeStore.swift:132`), which has only a
`forward: Bool` flag — there is no parameter or code path that adds the
remaining `To`/`Cc` participants of the thread. `ReplyBar`
(`MacMail/Features/Compose/ReplyBar.swift:96`, hosted in
`MacMail/Features/Viewer/EmailViewer.swift:165`) composes a reply to the sender
only.

**Follow-up item → spec Phase 2 (deliverable 2.4-adjacent, CMP-01):** add
reply-all that unions the thread's `To` + `Cc` recipients minus the sending
identity, with a sender-picker conflict path when an identity is among them.

### 3. Can the widget open the SQLite path? — **No. Confirmed defect.**

`MailWidgets/InboxWidget.swift:28` opens
`MailDatabase.defaultContainerURL().appending(path: "mail.sqlite")` with **no
app group argument**. `defaultContainerURL(appGroupID:)`
(`Packages/MailStorage/Sources/MailStorage/MailDatabase.swift:14–20`) only
resolves a shared container when an app group ID is supplied; with `nil` it
falls back to `URL.applicationSupportDirectory/MacMail` — resolved **inside
whichever process calls it**. The widget extension therefore resolves the path
in its own sandbox container, not the app's.

Entitlements confirm it: `MacMail/MacMail.entitlements` contains only
`com.apple.security.network.client` (no app group), and MailWidgets ships **no
`.entitlements` file at all**. The widget can never see the app's database and
always falls back to `SampleMailbox` placeholder data
(`InboxWidget.swift:30`).

**Follow-up item → spec Phase 4 (deliverable 4.1, SYS-01):** add an app-group
entitlement to both targets, pass the app group ID to
`defaultContainerURL(appGroupID:)` from app and widget, and migrate the DB
directory. A characterization test pinning the current fallback
(`testDefaultContainerURLFallsBackToProcessLocalApplicationSupport`,
`Packages/MailStorage/Tests/MailStorageTests/MailStorageTests.swift`) documents
the exact behavior Phase 4 replaces.

### 4. Are Info.plist keys present? — **Yes, keys present; value injection unresolved.**

`MacMail/App/Info.plist` contains both runtime-expected keys:

- `GoogleOAuthClientID` → `$(GOOGLE_OAUTH_CLIENT_ID)`
- `MicrosoftOAuthClientID` → `$(MICROSOFT_OAUTH_CLIENT_ID)`

and the project wires it in: `INFOPLIST_FILE = MacMail/App/Info.plist` on both
app configurations (`MacMail.xcodeproj/project.pbxproj:237,253`), alongside
`GENERATE_INFOPLIST_FILE = YES`. The code reads them via
`Bundle.main.object(forInfoDictionaryKey:)`.

Caveat: **neither `GOOGLE_OAUTH_CLIENT_ID` nor `MICROSOFT_OAUTH_CLIENT_ID` is
defined anywhere in the pbxproj** (no xcconfig in the repo either), so unless
the values are injected at build time the substitutions expand to empty
strings — sign-in would fail at the provider with a missing/blank client ID
rather than a missing key. This matches the survey's `[unverified]` flag on the
key name; the key names themselves are resolved and correct.

**Follow-up item → spec Phase 2 (accounts work, ACC-09 diagnostics):** surface a
diagnostic that reports whether the OAuth client ID settings resolved to
non-empty values, so misconfiguration is visible instead of a dead sign-in
flow.

## Regression tests

- Added: `testDefaultContainerURLFallsBackToProcessLocalApplicationSupport`
  (MailStorage) — pins the no-app-group fallback path that causes finding 3, so
  the Phase 4 fix flips this expectation deliberately.
- Findings 1, 2, and the OAuth-value caveat are app-target behaviors requiring
  a live IMAP server, a running UI process, or injected build settings; they
  are tracked as the follow-up items above instead of tests (per phase-0
  acceptance: failing test **or** concrete follow-up item).

## Verification limits

- CI (this phase) validates compilation of app + widget and runs the 16
  existing package tests plus the new one on a macOS 26 / Xcode 26 runner.
- No runtime exercise of IMAP/SMTP, OAuth sign-in, or the widget timeline was
  possible; sandboxed Linux environments cannot host macOS processes and CI
  runners cannot hold account credentials (spec §0: synthetic fixtures only).
