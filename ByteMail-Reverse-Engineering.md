# ByteMail Reverse Engineering Notes

**Investigation date:** 2026-11-27  
**Target:** `/Applications/ByteMail.app`  
**Bundle ID:** `co.bytemail.ByteMail`  
**Version/build:** 1.9.71 / 691  
**Executable:** arm64 Mach-O, SHA-256 `4814c8d8095489be54802e6dceb9d545c7aa28c3a51847cbcc3ac9498999282d`

## Executive summary

ByteMail is a native SwiftUI macOS mail client built around an embedded `MailEngine` module and a local SQLite store. It combines conventional email functions with model-assisted writing, an overnight autopilot, a sender screener, and an MCP interface for external AI clients. Its macOS surfaces include a sidebar/window UI, a menu-bar and notch interface, Dock state, and a WidgetKit extension.

The static evidence indicates that MCP access can read and organize mail, create drafts, and perform other mail and calendar actions. Sending is designed to wait for approval in ByteMail, with a narrower session-level trusted-reply exception. The app offers both hosted AI providers and local model endpoints. Its UI says mail read by an AI client goes to that client’s provider; this investigation did not verify network traffic or that product claim.

## Architecture

```mermaid
flowchart TD
    UI["SwiftUI app and AppState"]
    Engine["Embedded MailEngine"]
    DB["Local SQLite store and FTS5 search"]
    Mail["Google / Microsoft OAuth<br/>IMAP + SMTP / JMAP"]
    AI["AI model providers"]
    MCP["stdio MCP server<br/>AgentToolbox"]
    Client["MCP client connectors"]
    Auto["Overnight Autopilot<br/>Screener and review"]
    Apple["Calendar, Contacts, Speech,<br/>Translation and CloudKit"]
    Widget["WidgetKit extension"]
    Agent["LaunchAgent<br/>--agent every 5 minutes"]

    UI --> Engine
    Engine --> DB
    Engine --> Mail
    UI --> AI
    MCP --> Engine
    Client --> AI
    Auto --> Engine
    Auto --> AI
    UI --> Apple
    Widget --> DB
    Agent --> Engine
```

This is a static reconstruction. Hopper pseudocode for `AgentServer.run` shows it starting the mail logger, obtaining the mail-store URL, loading bundled Google and Microsoft OAuth providers, creating `MailEngine`, initializing `AgentToolbox`, and wiring an `MCPServer` to standard input/output. That is evidence of an MCP-over-stdio path; it is not a runtime observation. (REA Evidence `ev_64596f57366c777362bb7c0b5d6ff492cd69f029b46f16e01ffc6b877e74a119`.)

The `MailEngine` module appears embedded in the main executable rather than shipped as a separate framework. The executable’s symbols include types for mail storage, IMAP, SMTP, JMAP, OAuth, drafts, rules, agent tools, and synchronization. Hopper reported 71,831 procedure entries and 13,060 string objects. These are provider inventory counts, not source line counts; procedure and string discovery coverage is marked unknown. (REA Evidence `ev_05d7c69938bf994c0768f9077850dcfbfcbd94dbb8410360502c44ff2d4c3c82`, `ev_85ff23403d40608ab7c859e0bf1397799b862a1142bb522ee0520a6424b77f74`.)

### Bundle and platform components

- Main app: `/Applications/ByteMail.app/Contents/MacOS/ByteMail`, arm64 Mach-O, 57,244,064 bytes.
- Bundle ID: `co.bytemail.ByteMail`; minimum macOS version: 14.0.
- Widget extension: `co.bytemail.ByteMail.widgets`, with Accounts, Inbox, and Unread widgets.
- LaunchAgent: `co.bytemail.ByteMail.agent`; its plist invokes `ByteMail --agent` at five-minute intervals. This is the declared schedule, not evidence that a particular run occurred.
- Sparkle is bundled for automatic update checks.
- Linked frameworks include SwiftUI, AppKit, WebKit, SQLite, CloudKit, Contacts, AVFoundation, Speech, Translation, and FoundationModels (weak-linked).

## Design and user-facing surfaces

The compiled SwiftUI names and embedded source paths identify these UI areas:

- Main app, onboarding, activation, and application state.
- Sidebar, inbox tabs, message list, thread view, search overlay, and find bar.
- Compose windows, rich text, reply-address fields, attachments, HTML messages, and message-source windows.
- Settings for AI models, connectors, license, appearance, sidebar, shortcuts, and the notch.
- Assistant views, agent approvals, autopilot review, promises, receipts, and unsubscribe flows.
- Separate windows and a glass-style component family (`GlassWindow`, `GlassPlate`, and `GlassCircleButton`).

The app has a distinctive menu-bar/notch surface. Embedded names include `NotchPanel`, `NotchMorph`, `NotchVoice`, `NotchBrief`, `NotchPeek`, and `NotchSending`, suggesting separate states for voice, previews, send progress, and the morning brief. It also has Dock icon/badge components, sidebar customization, and user-selectable themes. These names establish UI structure, not exact appearance or animation. No live screenshot was captured.

The asset catalog has 24 catalog records, including the app icon, icon renditions, colors, gradients, an envelope asset, and Aqua/Dark Aqua appearance variants. (Observed with macOS `assetutil`.)

The app’s permission text describes voice input on Control–Option–Space, and the executable links Speech and AVFoundation. It also requests access for contacts, calendars, and local network connections. Permission descriptions establish declared capabilities and intended use, not that access was granted or used.

## Feature inventory

### Mail and account management

- Google and Microsoft OAuth sign-in.
- Generic IMAP/SMTP account setup and JMAP support.
- Threads, search, folders, labels, inbox tabs, message flags, drafts, multiple identities, attachments, and HTML mail.
- Export/import mailbox operations are present in the executable’s symbol inventory.
- The app supports unsubscribe links and one-click unsubscribe headers.

### Organization, safety, and follow-up

- User-defined mail rules and rule evaluation.
- Sender blocking/trust, muted threads, snoozes, reminders, and inbox classification.
- Phishing-related code, one-time-code and magic-link types, and newsletter handling.
- Remote-image and tracker-related code, read receipts, message-open tracking, and unsubscribe state.
- Promise detection/tracking and an interface for marking promises done.

These capabilities are supported by compiled type names, UI strings, and the local database schema. The presence of a type or schema table does not establish its exact runtime behavior.

### AI assistant and model providers

Compiled names and settings strings identify assistant views, AI-model settings, summaries, translation, reply writing, contact lookup, calendar operations, and promise extraction. The app links FoundationModels and Translation, but their availability and actual use depend on the runtime and settings.

Embedded configuration/UI strings name hosted OpenAI, Anthropic, and OpenRouter APIs, as well as OpenAI-compatible local model endpoints for LM Studio and Ollama. The UI describes AI API keys as stored in Keychain. Remote-model use can send email context to the selected model provider; the app’s UI says mail is not put on ByteMail’s servers and that an AI client’s provider receives mail that client reads. These are app claims, not captured network facts.

### MCP server and connectors

The app includes both `MCPServer`/`AgentToolbox` types and an `MCPClient`, so it has two roles:

1. It can expose selected ByteMail capabilities to external MCP-speaking AI clients through a stdio server (`--mcp` appears in embedded setup instructions).
2. It can connect to other MCP servers, with UI examples including Linear and Notion.

Embedded tool-name strings include `list_accounts`, `list_threads`, `search_messages`, `get_thread`, `get_message`, `find_attachments`, `get_attachment`, `find_people`, `find_contacts`, `list_calendar_events`, `create_calendar_event`, `list_drafts`, `create_draft`, `update_draft`, `delete_draft`, `send_draft`, `list_rules`, `create_rule`, `delete_rule`, `create_folder`, `remove_label`, `block_sender`, `list_promises`, and `mark_done`. This is a string-derived inventory, not a verified exhaustive export of tool schemas.

The app’s embedded agent guidance says sending waits for approval in ByteMail unless the user has trusted replies to those recipients in that conversation for the current session. It recommends creating a draft for user review. The database schema has an `agent_trust_replies` key scoped by session, account, thread, and address, plus agent approval/activity tables. The product text and schema support a default approval workflow with a narrower trusted-reply exception; no live MCP request was tested.

### Overnight Autopilot and Screener

The app includes an overnight autopilot, a Screener, and a morning review/brief. Settings strings include controls for filing newsletters, setting aside pitches, flagging urgent messages, writing replies, and selecting newsletters to keep in the inbox. UI copy says that some first-time senders wait in the Screener until allowed or blocked, while newsletters, receipts, and verification codes go straight through.

The `AutopilotCenter.tick` pseudocode checks a saved preference and an overnight time window before invoking the asynchronous run. The code includes review operations for editing, sending, approving, keeping, opening, and undoing autopilot items. (REA Evidence `ev_1ae2200f8917057660f0079a93905a5c0b29aab7bd8e426ce8c3f12455ea9360`.)

### Other macOS features

- WidgetKit Accounts, Inbox, and Unread widgets.
- Dock badge/icon and menu-bar/notch features.
- Calendar and Contacts integration.
- Voice input and message translation.
- Share/compose services for selected text and files; `mailto:` and `bytemail:` URL handling.
- Read receipts, summaries, promises, subscriptions/unsubscribe UI, and configurable appearance/shortcuts.

## Local data model

The app’s local store is `~/Library/Application Support/ByteMail/mail.sqlite`. I inspected only the SQLite schema, not account configurations, messages, or credentials.

The schema includes:

- `messages`, `messages_fts`, `folders`, `accounts`, `identities`, and `addresses`.
- `drafts`, `sent_drafts`, `server_draft_ids`, and draft cleanup/copy tracking.
- `rules`, `rule_verdicts`, inbox tabs, sender categories, blocked/trusted senders, and muted threads.
- `attachments` represented in message metadata and `inline_pictures` blobs.
- `summaries`, `writing_profiles`, `writing_learned`, promises, reminders, snoozes, and autopilot items.
- `message_opens`, `message_receipts`, `read_notices`, `sent_tracking`, and `message_reactions`.
- `agent_settings`, `agent_requests`, `agent_activity`, `agent_trust_replies`, and agent approval state.
- `jmap_ids`, local folders/messages, storage/sync state, and an FTS5 search index over subject, sender, recipients, body, and attachment names.

The bundle also contains iCloud sync components and links CloudKit. The exact sync scope was not traced, so the schema’s `cloud` columns should not be read as proof that all messages or account data sync.

## Network and security observations

- The executable contains endpoint strings for Google and Microsoft OAuth/Graph, Fastmail JMAP, local model services, and the named hosted model providers.
- `Info.plist` sets `NSAppTransportSecurity.NSAllowsArbitraryLoads` to true. This is an app-wide App Transport Security exception. It does not show that the app actually sends cleartext requests; local model endpoints are one documented HTTP use.
- AI and MCP features create data-flow boundaries: a local model endpoint, hosted model provider, or external MCP client/server may receive the context/actions the user enables. The app’s privacy copy is not a substitute for observing traffic.
- The app requires a license (`BMRequireLicense` in its plist) and contains activation/license-management UI and code.

## Evidence and limits

### Static observations

- Bundle metadata, LaunchAgent plist, widget extension metadata, linked frameworks, embedded strings/symbols, asset-catalog metadata, SQLite schema, and selected Hopper pseudocode were inspected.
- Main static REA evidence includes:
  - `ev_64596f57366c777362bb7c0b5d6ff492cd69f029b46f16e01ffc6b877e74a119` — `AgentServer.run` pseudocode.
  - `ev_1ae2200f8917057660f0079a93905a5c0b29aab7bd8e426ce8c3f12455ea9360` — Autopilot scheduling/tick pseudocode.
  - `ev_5550af8a60ce40208447e775bf9656e1c7c258326b528f0cf552bb243e2b05b4` — selected feature strings.
  - `ev_4652e76d369666cadd3b25882f81beec4befd5fe48be0c796a5718212c8b3caf` — embedded UI/source-path strings.
  - `ev_05d7c69938bf994c0768f9077850dcfbfcbd94dbb8410360502c44ff2d4c3c82` — procedure inventory.

### Unknown or unverified

- No live app execution or UI screenshot was captured. Exact screen layout, animations, and runtime state remain unknown.
- No network traffic was captured; actual API calls, payloads, TLS behavior, and privacy-copy accuracy remain unverified.
- No email, account, credential, or user preference records were read.
- Feature names and strings can describe code paths that are disabled or conditional. Static evidence does not prove that a feature ran.
- Procedure/string inventory coverage is provider-reported and marked unknown; it is not a guarantee of complete program discovery.
