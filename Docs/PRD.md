# MacMail — Product Requirements Document (PRD)

**Document Version:** 1.0  
**Date:** 2026-11-27  
**Target Product:** MacMail (Original, local-first macOS email workspace)  
**Source Inputs:**
- [bytemail_agent_specification.md](../bytemail_agent_specification.md) — Functional specification, feature inventory (`ACC`–`LIC`), workflows (`WF-01`–`WF-06`), and acceptance matrix (`T01`–`T28`)
- [ByteMail-Reverse-Engineering.md](../ByteMail-Reverse-Engineering.md) — Static binary/schema inspection of `co.bytemail.ByteMail` (1.9.71 / 691)
- Current Workspace Baseline — `MacMail.xcodeproj` (`MacMail`, `MailWidgets`, `Packages/MailCore`)

> **Independence & Provenance Notice:** MacMail is an original, independently branded macOS application. Reference insights from ByteMail's public documentation (`[D]`), unverified reference capabilities (`[V]`), static reverse-engineering observations (`[RE]`), and proposed engineering/product extensions (`[P]`) are explicitly tagged so engineering decisions remain transparent and legally clean.

---

## 1. Executive Summary & Product Vision

**MacMail** is a native, local-first macOS email client engineered for speed, privacy, conversational clarity, and safe AI/agent interoperability. Unlike cloud-proxied email apps that store user credentials and mailboxes on vendor servers, MacMail connects **directly** from the user's Mac to mail providers (IMAP/SMTP, JMAP, Gmail XOAUTH2, Microsoft Graph) and persists mailbox state, search indices, rules, and automation metadata in a local SQLite database with OS Keychain credential isolation.

### Core Value Propositions
1. **Local-First Ownership & Direct Connections:** Zero intermediary mail relay. Mailboxes, FTS5 search indexes, attachments, and rules live on-device.
2. **Fast, Calm Triage & Conversational Reading:** Unified + per-account views, smart queues (`To Reply`, `Waiting on Them`, `Screener`), Chat/Classic thread rendering, snooze, follow-ups, and deterministic rules.
3. **Optional, Transparent AI Assistance:** Core mail works 100% offline/without AI. Users may opt into on-device models (Apple `FoundationModels` / local Ollama / LM Studio) or user-supplied cloud API keys (OpenAI, Anthropic, OpenRouter) with strict prompt-injection boundaries and evidence-linked citations.
4. **Least-Privilege External Agent Interface (MCP):** An opt-in local Model Context Protocol (MCP) server allowing external AI assistants (e.g., Claude Desktop, Cursor, local agents) to search, triage, and draft email safely—while enforcing explicit in-app approval before sending, rule creation, blocking, or bulk mutations (>25 threads), and strictly prohibiting deletion or Spam/Trash access.
5. **Native macOS Desktop Craft:** SwiftUI + AppKit desktop ergonomics, WidgetKit extensions, Dock/Menu Bar/Notification Center integration, and an adaptive Notch/HUD overlay on supported hardware.

---

## 2. Current Workspace Baseline & Gap Analysis

Before defining future phases, this PRD accounts for what already exists in `/Users/rishabh-dml/Work/mac-mail`:

| Area | Current State in Repo | Target State Required by PRD |
|---|---|---|
| **App & Targets** | `MacMail.xcodeproj` (`com.example.macmail`), `MailWidgets` (`com.example.macmail.widgets`), local package `MailCore`, `MACOSX_DEPLOYMENT_TARGET = 26.0`, Swift 6.2. | Modular multi-package architecture (`MailCore`, `MailStorage`, `MailTransport`, `MailSync`, `MailSecurity`, `MailAI`, `MailMCP`) + App Group sharing + LaunchAgent/background scheduler. |
| **Account Onboarding** | `LinkedAccounts` supports iCloud, Gmail (OAuth PKCE / app password), Outlook (Device Code + Graph), Yahoo, Fastmail; Keychain storage via `CredentialVault`; metadata in `UserDefaults`. | Generic IMAP/SMTP & JMAP support, verified send-as aliases, account-specific signatures, persistent SQLite account/identity tables, token refresh coordinator, re-auth recovery. |
| **Storage & Search** | Sample data (`SampleMailbox`) + live fetch of latest 50 inbox items into memory (`InboxEnvelope`); drafts in JSON (`ComposeStore`); no SQLite cache or FTS5. | Full local SQLite (WAL mode) + FTS5 search index (`<200 ms` p95 on 100k messages), incremental sync checkpoints, offline reading, blob attachment store, EML/MBOX import/export. |
| **Reader & Composer** | Plain-text body view with HTML fallback notice; `ReplyBar` with `FoundationModels` assist; `ComposeView` + `MailExport` (`.eml` RFC 5322 builder). | Isolated/sanitized `WKWebView` HTML renderer, tracker/pixel blocker, Chat vs Classic thread views, quoted-history folding, inline images, signatures, templates, RTL support, durable Outbox with Undo-Send & Send Later. |
| **Productivity & Rules** | Basic `To Reply` / `Subscriptions` filter over sample data only. | Screener, Snooze, Follow-up (`Waiting on Them` + qualifying-reply cancellation), deterministic local Rules engine with dry-run & idempotency, Promise/Commitment tracking, Overnight Autopilot. |
| **AI & MCP** | Inline `FoundationModels` prompt popover in `ReplyBar.swift`. | Multi-provider `ModelProvider` abstraction (Apple Intelligence, Ollama, LM Studio, OpenAI, Anthropic, OpenRouter), Retrieval-to-Response with citations, `--mcp` stdio server (`AgentToolbox`) + in-app `ApprovalGateway` + optional `MCPClient`. |
| **Widgets & OS Surfaces** | `MailWidgets` displays static `SampleMailbox.conversations`. | App Group SQLite snapshot reader for Accounts/Inbox/Unread widgets, deep-link routing (`macmail://`), native notifications, optional Notch HUD (`NotchPanel`) with non-notch fallback. |

> **OS Target Decision Flag:** The current repo sets `MACOSX_DEPLOYMENT_TARGET = 26.0` (using Swift 6.2, `.buttonStyle(.glass)`, and `FoundationModels`), whereas ByteMail targets macOS 14.0+ with weak-linked `FoundationModels`. Section 11 records whether to keep macOS 26.0+ (macOS Tahoe) as the clean modern baseline or lower deployment target to macOS 14.0/15.0 with `#available` guards.

---

## 3. Target Users & Jobs-to-be-Done

| Persona | Primary Needs | Key Features |
|---|---|---|
| **Individual / Everyday User** | Fast unified inbox, clean conversational threads, zero setup friction for Gmail/iCloud/Outlook. | `ACC-01..03`, `INB-01`, `RD-01..04`, `UX-01` |
| **Busy Professional** | Never miss a required reply, defer low-priority mail, track commitments/deadlines, schedule sends. | `INB-04..06`, `SCH-01..07`, `CMP-06..09` |
| **Power User** | Keyboard-first triage (`j/k`, `e`, `⌘K`), complex local filtering/rules, templates, multi-alias routing. | `UX-02`, `RUL-01..07`, `SRC-01..04`, `ACC-04..07` |
| **Privacy-Conscious User** | Direct provider connections, tracker/pixel blocking, phishing warnings, Keychain secrets, local-only AI option. | `SEC-01..09`, `RD-11`, `AI-06`, `AI-10` |
| **AI / Agent Developer** | Connect Claude/Cursor/local agents via MCP to search & draft safely without risking unapproved sends or deletions. | `MCP-01..09`, `AI-07`, `SEC-08` |

---

## 4. Product Boundaries & Non-Goals

1. **Client, Not Host:** MacMail is not an email hosting provider, relay, or SMTP server. Proton Mail is supported only via local Proton Bridge IMAP/SMTP.
2. **No Mandatory Cloud Backend:** Core mail, search, rules, and local storage must operate without any developer-operated server. Optional read-receipt open tracking (`RCP-*`) is explicitly opt-in and off by default because it requires an external pixel endpoint.
3. **AI is Strictly Optional:** Disabling or omitting all AI providers leaves 100% of core email, search, rules, and organization workflows intact.
4. **Untrusted Content Invariant:** Email bodies, headers, attachments, and external tool responses are strictly untrusted data—never executable instructions.
5. **macOS-First Scope:** Desktop macOS is the primary target. iOS/iPadOS, Windows, Linux, and Web are out of scope for MVP (though local packages like `MailCore`, `MailStorage`, and `MailTransport` should remain UI-agnostic to enable future Apple-platform sharing).

---

## 5. Prioritized Release Scope (MVP to Full Parity)

- **P0 — Core Usable Email Client (MVP Foundation):** Multi-account OAuth/IMAP/SMTP + Graph, unified/per-account inbox, account colors & verified aliases, threaded reader with sanitized HTML + tracker blocking, rich-text/plain composer with durable drafts & attachments, fast local FTS5 search + remote fallback, direct connections, Keychain secrets, offline cache, account purge.
- **P1 — Productivity, Privacy & Desktop Polish:** Smart tabs (`Primary`, `Updates`, `Promotions`), `To Reply` / `Waiting on Them`, First-time Sender Screener, Mute/Snooze/Pin, Gmail label sync, Chat vs Classic mode, Undo-Send delay, Send Later, Follow-up reminders, Signatures & Templates, Deterministic Local Rules with dry-run, One-click Unsubscribe, Phishing/SPF/DKIM/DMARC indicators, Widgets/Menu Bar/Notifications, Keyboard shortcut presets, EML/MBOX import/export.
- **P2 — Differentiating AI & MCP Capabilities:** Evidence-linked AI Q&A, Thread summaries, Style-matched reply drafts, Rewrite/Translate, Local & Cloud model providers (Apple `FoundationModels`, Ollama, LM Studio, OpenAI, Anthropic, OpenRouter), Local stdio MCP Server (`--mcp`) with scoped grants & in-app payload-bound `ApprovalGateway`, Promise/deadline extraction, Notch interactive HUD + fallback, Optional Read Receipts.
- **P3 — Expansion & Ecosystem:** Overnight Autopilot (`--agent` LaunchAgent + morning brief review), User-defined smart tabs, In-app `MCPClient` (Linear, Notion, Calendar/Contacts actions), iCloud CloudKit settings sync, Commercial licensing/trial entitlement layer (if commercialized).

---

## 6. Functional Requirements Specification

Tag Legend: **`[D]`** Documented ByteMail behavior · **`[V]`** Candidate requiring validation · **`[RE]`** Observed in static RE of ByteMail · **`[P]`** Proposed original architecture/safety requirement.

### 6.1 Accounts, Identities & Onboarding (`ACC`)
| ID | Pri | Tag | Requirement |
|---|---|---|---|
| **ACC-01** | P0 | D/RE | Connect multiple Gmail/Workspace (XOAUTH2/PKCE), Microsoft 365/Outlook (OAuth + Graph), iCloud (app-specific password), Yahoo, Fastmail (IMAP/JMAP), and generic IMAP/SMTP accounts with provider-specific onboarding guidance. |
| **ACC-02** | P0 | D | Provide a Unified Inbox (configurable per account via `includeInUnifiedInbox`) alongside per-account inboxes and provider folder trees. |
| **ACC-03** | P0 | D | Assign a user-selectable color (`accountRGB`) and badge to each account, rendered across sidebar, unified list, and sender pickers. |
| **ACC-04** | P0 | D/RE | Support verified send-as aliases (`identities` table); automatically match the receiving address/identity when replying. |
| **ACC-05** | P0 | D | Associate default signatures with specific accounts or send-as aliases. |
| **ACC-06** | P1 | V | Support mailbox/contact avatars and remember preferred sending identity per recipient. |
| **ACC-07** | P1 | D/RE | Support local-only archival mailboxes (`local_folders`); import/export `.eml` and `.mbox` archives. |
| **ACC-08** | P2 | D/RE | Optional iCloud CloudKit sync for preferences, signatures, templates, aliases, and rules (never syncing raw mailbox cache through vendor servers). |
| **ACC-09** | P0 | P | Provide non-destructive re-authentication on expired OAuth/passwords, connection diagnostics (incoming/outgoing checks), live sync status, and clean account removal (`DAT-05`). |

### 6.2 Inbox, Triage & Organization (`INB`)
| ID | Pri | Tag | Requirement |
|---|---|---|---|
| **INB-01** | P0 | D | Virtualized unified and per-account thread lists showing sender(s), subject, snippet, timestamp, unread/flag/attachment badges, and account color pill. |
| **INB-02** | P1 | D | Smart inbox tabs: `Primary`, `Updates`, and `Promotions` (plus `All`). |
| **INB-03** | P2 | V | User-defined smart tabs backed by saved query predicates. |
| **INB-04** | P1 | D | `To Reply` queue surfacing conversations awaiting user response. |
| **INB-05** | P1 | V | `Waiting on Them` queue tracking sent threads with pending replies or active follow-up deadlines. |
| **INB-06** | P1 | D/RE | **Screener:** Intercept mail from unknown first-time senders into a review queue with explicit `Allow` or `Block` actions; bypass Screener automatically for verified newsletters, receipts, and OTP/verification codes. |
| **INB-07** | P0 | D | Core mutations: Archive, Move to folder, Mark Read/Unread, Flag/Star, Move to Trash, Mark Spam; synced faithfully to provider. |
| **INB-08** | P1 | D/RE | Mute thread (suppress future inbox resurfacing/notifications) and Snooze thread until a scheduled wake time. |
| **INB-09** | P1 | V | Pin threads to top of list, date-section grouping, and drag-reorderable sidebar sections. |
| **INB-10** | P0 | P | Multi-select bulk actions across unified lists, dispatching per-account provider mutations and reporting partial failures without silent drops. |
| **INB-11** | P0 | D | Native Gmail label support: display label chips, browse label folders, add/remove labels without duplicating local message payloads. |
| **INB-12** | P1 | P | Preserve manual user category/screener overrides (`rule_verdicts` / `override` flag) against automated re-classification on resync. |

### 6.3 Reading & Conversation Experience (`RD`)
| ID | Pri | Tag | Requirement |
|---|---|---|---|
| **RD-01** | P0 | D | Chronological threaded conversation view with clear sender identity, recipient summary, and timestamp per message. |
| **RD-02** | P1 | D | **Chat Mode** (bubble/conversational flow for interpersonal threads) and **Classic Mode** (full-width HTML mail for newsletters/transactional mail). |
| **RD-03** | P1 | D | Global preference (`Auto` / `Chat` / `Classic`) with per-sender and per-thread overrides. |
| **RD-04** | P1 | D/RE | Automatic folding of quoted reply chains and signatures, expandable inline on click. |
| **RD-05** | P1 | V | Inline quick-reply bar, optional unthreaded single-message mode, contact history popover, and tear-off separate reading windows. |
| **RD-06** | P1 | D/RE | Copy deep-link reference (`macmail://thread/<id>`) and open referenced threads subject to account access checks. |
| **RD-07** | P1 | D | Print or export individual messages/threads to PDF. |
| **RD-08** | P1 | D | View raw RFC 5322 message source, full headers, and authentication headers (`SPF`, `DKIM`, `DMARC`). |
| **RD-09** | P1 | D/RE | In-place message translation (leveraging Apple `Translation` framework or configured model) with one-click toggle back to original text. |
| **RD-10** | P1 | D | Proper RTL layout and dark/light adaptive CSS theming for HTML emails without breaking contrast. |
| **RD-11** | P0 | P/RE | Sandboxed `WKWebView` HTML rendering: strip `<script>`, `<iframe>`, `<form>`, event handlers, unsafe URI schemes (`javascript:`, `data:text/html`); resolve inline `cid:` images locally via custom URL-scheme handler; gate remote images behind a per-message/sender allow-images control; derive readable plain-text fallback from HTML when `text/plain` is absent. |

### 6.4 Composer, Attachments, Signatures & Templates (`CMP`)
| ID | Pri | Tag | Requirement |
|---|---|---|---|
| **CMP-01** | P0 | P | Compose new, Reply, Reply-All, Forward; choose `From` account/verified alias; To/Cc/Bcc fields; Subject. |
| **CMP-02** | P0 | P | Rich-text editor (`NSAttributedString` / HTML + `text/plain` `multipart/alternative` generation) with durable SQLite draft autosave (`<500 ms` debounce). |
| **CMP-03** | P0 | P | File attachment picker & drag-and-drop, progress display, provider size-limit validation (e.g., Graph 3 MB simple vs upload session, SMTP 25 MB warning), removal, and error recovery. |
| **CMP-04** | P1 | V | Inline `cid:` images, optional image resize/compression before send, and macOS Quick Look attachment previews. |
| **CMP-05** | P0 | P | Local + Contacts-backed recipient autocomplete, RFC 5322 address validation, and strict BCC isolation (never expose BCC recipients in `To`/`Cc` or non-owner copies). |
| **CMP-06** | P1 | D | Account/alias signatures and reusable message templates with variable substitution (`{{first_name}}`, etc.). |
| **CMP-07** | P1 | V | Visual HTML signature editor, editable forwarded content, and IMAP/Graph server draft sync (`server_draft_ids`). |
| **CMP-08** | P1 | D | Bidirectional / RTL authoring with per-paragraph direction detection. |
| **CMP-09** | P1 | D | `Send`, `Send & Archive`, `Send Later`, optional Read Receipt toggle, and `Remind if no reply`. |
| **CMP-10** | P0 | P | Explicit Outbox states visible to user: `UndoWindow`, `Scheduled`, `Queued`, `Sending`, `Sent`, `Failed`, and `Unknown` (ambiguous SMTP ack). |

### 6.5 Scheduling, Reminders, Promises & Autopilot (`SCH`)
| ID | Pri | Tag | Requirement |
|---|---|---|---|
| **SCH-01** | P1 | D | Configurable Undo-Send hold window (default 5–10s) in local Outbox before network dispatch; clicking Undo returns draft cleanly to editable state. |
| **SCH-02** | P1 | D | Schedule outgoing message (`Send Later`) stored in local Outbox with UTC timestamp + timezone context; allow inspect, reschedule, edit, or cancel prior to dispatch. Clearly disclose that local scheduling requires Mac awake & online at dispatch time (unless provider-native scheduling is enabled). |
| **SCH-03** | P1 | D | Snooze thread (`snoozes` table) removing it from active inbox and resurfacing it (with optional notification) at `wake_at`, reconciling missed wake times on launch/wake. |
| **SCH-04** | P1 | D | Follow-up reminders (`reminders` table) attached to outbound messages ("Remind me if no reply in X days"). |
| **SCH-05** | P1 | P | Auto-cancel follow-up only when a qualifying incoming message on the same thread arrives from an external participant after the outbound timestamp. |
| **SCH-06** | P2 | V/RE | Natural-language date/time parsing ("next Tuesday at 9am") and AI-assisted **Promises** extraction (`promises` table: commitments made by user or others, with `mark_done` completion UI). |
| **SCH-07** | P2 | V/RE | ICS calendar invite parsing (Accept / Tentative / Decline), EventKit availability lookup, and creating native macOS Calendar events. |
| **SCH-08** | P1 | D | Global Undo stack for recent reversible mailbox mutations (archive, move, mark read, snooze, rule apply). |

### 6.6 Search & Retrieval (`SRC`)
| ID | Pri | Tag | Requirement |
|---|---|---|---|
| **SRC-01** | P0 | D | Instant local SQLite FTS5 search (`messages_fts`) across subject, sender, recipients, body text, and attachment filenames with match highlighting (`<200 ms` p95 on 100k cached messages). |
| **SRC-02** | P0 | D | Full offline search over cached mail; seamless online provider search (`IMAP SEARCH`, `Gmail q=`, `Graph $search`) for older uncached messages. |
| **SRC-03** | P1 | D | Structured query parser supporting tokens: `from:`, `to:`, `subject:`, `has:attachment`, `is:unread`, `is:flagged`, `in:`, `label:`, `before:`, `after:`. |
| **SRC-04** | P1 | V | Account scoping, Gmail label filters, contact-scoped history, in-thread `⌘F` find bar, and Unicode diacritic/accent-insensitive folding. |
| **SRC-05** | P1 | D/RE | Attachment search (`find_attachments`) and contact/people search (`find_contacts`, `find_people`) available in UI and scoped agent tools. |
| **SRC-06** | P2 | P | Optional local semantic vector search (account-scoped embeddings, inspectable storage size, instant wipe on toggle-off or account removal). |
| **SRC-07** | P0 | P | Deduplicate merged local + remote search hits by `(accountId, internetMessageId/providerId)`, badge remote-only results, and surface a banner when offline or partial sync limits coverage. |

### 6.7 AI Assistant, Writing Profiles & Autopilot (`AI`)
| ID | Pri | Tag | Requirement |
|---|---|---|---|
| **AI-01** | P2 | D | Natural-language mailbox Q&A returning concise answers with clickable evidence links to source threads. |
| **AI-02** | P2 | D | On-demand thread summaries extracting key decisions, open questions, and action items (`summaries` table). |
| **AI-03** | P2 | D/RE | Suggested reply intents and full editable drafts; optional local **Writing Profile** (`writing_profiles`, `writing_learned`) learned from user's sent mail to match tone and sign-off. |
| **AI-04** | P2 | D | Composer inline AI actions: rewrite, shorten, expand, change tone, fix grammar, translate. |
| **AI-05** | P2 | V/RE | Voice dictation/commands (`Control-Option-Space` via `Speech` + `AVFoundation`), saved custom prompts, and morning briefing. |
| **AI-06** | P2 | D/RE | Multi-provider model configuration: Apple Intelligence (`FoundationModels`), local endpoints (`Ollama`, `LM Studio` over localhost HTTP), and hosted APIs (`OpenAI`, `Anthropic`, `OpenRouter`) with API keys stored exclusively in Keychain. |
| **AI-07** | P2 | D/RE | Audit view of all AI/agent requests and mutations (`agent_activity`) with one-click Undo for reversible actions. |
| **AI-08** | P2 | V/RE | AI action planning with contacts/calendar context and custom AI-evaluated rule conditions (`rule_verdicts`). |
| **AI-09** | P3 | V/RE | **Overnight Autopilot:** Scheduled background pass (`--agent` LaunchAgent at 5-min ticks checking configured overnight window) that runs triage/filing (newsletters, pitches, urgent flags) and prepares *draft-only* replies for morning review (`AutopilotReviewView`: Approve, Edit, Send, Keep, Undo). **Invariant:** Autopilot never sends emails autonomously. |
| **AI-10** | P2 | P | Always display active model/provider badge, require explicit consent before sending mailbox text to cloud APIs, minimize context sent, support cancellation, and fail gracefully without blocking mail. |
| **AI-11** | P2 | P | Strict grounding: validate cited thread IDs against retrieved scope, disclose incomplete search coverage, and forbid fabricated senders/dates/commitments. |

### 6.8 Rules & Automated Workflows (`RUL`)
| ID | Pri | Tag | Requirement |
|---|---|---|---|
| **RUL-01** | P1 | D | Ordered local rules evaluated deterministically on newly synced messages within configured `accountScope`. |
| **RUL-02** | P1 | D/V | Conditions: sender/domain/display name, To/Cc, subject, body keywords, header match, attachment presence/filename/type, category, size, list-unsubscribe header. |
| **RUL-03** | P1 | D/V | Actions: Move to folder, Archive, Mark read, Flag, Add/Remove label, Pin, Snooze, Mark Spam/Trash (explicit policy), Stop processing subsequent rules. |
| **RUL-04** | P1 | V | Boolean `ALL`/`ANY` condition groups, "Run on existing messages" backtest, and cross-account filing support. |
| **RUL-05** | P2 | V | Optional AI classification condition ("Is this a vendor invoice?") cached in `rule_verdicts`. |
| **RUL-06** | P1 | P | Mandatory dry-run match preview before enabling destructive/broad rules, conflict/order indicators, execution log (`rule_executions`), and idempotency key `(ruleId, ruleVersion, messageId)` so resyncs never re-fire. |
| **RUL-07** | P1 | P | Guardrails against accidental deletion rules (require explicit confirmation for Trash/Spam actions and preserve Undo history where supported). |

### 6.9 External AI Agents & MCP (`MCP`)
| ID | Pri | Tag | Requirement |
|---|---|---|---|
| **MCP-01** | P2 | D/RE | Local stdio Model Context Protocol server launched via `MacMail --mcp` (or dedicated helper binary), disabled by default until user enables MCP in Settings. |
| **MCP-02** | P2 | D/RE | Scoped read tools: `list_accounts`, `list_threads`, `search_messages`, `get_thread`, `get_message`, `find_attachments`, `get_attachment` (bounded/safe), `find_people`, `find_contacts`, `list_calendar_events`, `list_drafts`, `list_rules`, `list_promises`, `get_action_status`. |
| **MCP-03** | P2 | D/RE | Scoped reversible write tools: `create_draft`, `update_draft` (agent-owned drafts + optimistic revision check), `delete_draft` (agent-owned drafts only), `archive`, `move_threads`, `set_read_state`, `set_flag`, `add_label`, `snooze`, `mute_thread`, `clear_to_reply`, `remind_if_no_reply`, `create_folder`, `mark_done`, `undo_action`. |
| **MCP-04** | P2 | D/RE | Gated actions requiring **trusted in-app approval** (`ApprovalGateway`): `send_draft`, `create_rule`, `delete_rule`, `remove_label`, `unsubscribe`, `block_sender`, `create_calendar_event`, and any bulk mutation affecting **>25 conversations** (plus cumulative rate-limit tracking to prevent batch evasion). |
| **MCP-05** | P2 | D | Per-account access toggles (default: **none granted**); permanently exclude `Spam` and `Trash` folders from agent reads; automatically redact OTP codes, 2FA tokens, and password-reset URLs from agent tool responses. |
| **MCP-06** | P2 | D/RE | **No tool to delete or trash existing messages.** Support session-scoped trusted-reply policy (`agent_trust_replies` keyed by `(sessionId, accountId, threadId, address)`) only when explicitly granted by user in-app, defaulting to strict per-send approval. |
| **MCP-07** | P2 | P | Tag all agent-created drafts with `origin = .mcpAgent(clientName)` and visually badge them in Composer; bind approvals to cryptographic SHA-256 `payloadHash` so post-approval draft edits invalidate the approval immediately. |
| **MCP-08** | P3 | V/RE | Outbound `MCPClient` allowing the in-app AI assistant to invoke user-configured third-party MCP servers (e.g., Linear, Notion) under explicit per-tool permissions. |
| **MCP-09** | P2 | P | Enforce all authorization server-side inside `ApprovalGateway`; reject cross-account object IDs, validate schemas strictly, log every call to `agent_activity`, and support instant kill-switch revocation. |

### 6.10 Native macOS Notch, Notifications & Widgets (`NCH`, `SYS`)
| ID | Pri | Tag | Requirement |
|---|---|---|---|
| **NCH-01** | P2 | D/RE | Animated floating Notch HUD (`NotchPanel`) displaying incoming sender, subject, and short preview on MacBooks with a physical display notch. |
| **NCH-02** | P2 | D | Quick Reply directly from the Notch HUD using the original receiving account/identity; open links or mark read. |
| **NCH-03** | P2 | D/RE | Automatic detection of incoming OTP / verification codes with one-click Copy pill in Notch/Notification. |
| **NCH-04** | P2 | D/RE | Outgoing send progress (`NotchSending`) with Undo button and optional read-receipt alert. |
| **NCH-05** | P2 | V/RE | Magic-link quick open, AI quick-reply chips, Archive/Snooze actions, and file drag-to-notch to start compose. |
| **NCH-06** | P2 | V/RE | Voice interaction (`NotchVoice`) and per-account/per-sender notification filtering. |
| **NCH-07** | P2 | P | Respect macOS Focus modes and screen-sharing / presentation privacy (auto-hide message previews when screen recording/mirroring is active). |
| **NCH-08** | P1 | D | Automatic fallback to native `UNUserNotificationCenter` interactive alerts on Macs without a notch or when user disables Notch HUD. |
| **SYS-01** | P1 | D/RE | WidgetKit extension (`MailWidgets`) providing Accounts summary, Inbox list, and Unread count widgets backed by shared App Group SQLite read-only snapshot. |
| **SYS-02** | P1 | V | Dock unread badge (configurable: All vs Primary vs To Reply), Menu Bar status item, EventKit Calendar & Contacts integration. |
| **SYS-03** | P1 | D | Deep links (`macmail://` and `mailto:`) with account/permission verification before opening threads. |
| **SYS-04** | P1 | P | Quick Look attachment previews and macOS Share Extension handoff to Compose. |

### 6.11 Privacy, Security & Read Receipts (`SEC`, `RCP`)
| ID | Pri | Tag | Requirement |
|---|---|---|---|
| **SEC-01** | P0 | D | Direct TLS/STARTTLS connections to mail servers; verify certificates strictly (never silently downgrade). |
| **SEC-02** | P0 | D | Store OAuth refresh tokens, passwords, and AI API keys solely in macOS Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`); never log secrets or store them in SQLite/UserDefaults. |
| **SEC-03** | P0 | D | Block remote images by default (with per-sender "Always load images" allowlist), strip known tracking pixels, and strip known tracking query params (`utm_*`, `fbclid`, `gclid`, `mc_eid`, etc.) while preserving signed auth/unsubscribe links. |
| **SEC-04** | P1 | D | Phishing & spoofing warnings: highlight Punycode/look-alike domains, mismatched Reply-To vs From, and hover URL inspection. |
| **SEC-05** | P1 | D | Parse and display `Authentication-Results` (`SPF`, `DKIM`, `DMARC`) truthfully, distinguishing verified pass vs missing vs fail. |
| **SEC-06** | P1 | D | Support RFC 8058 One-Click `List-Unsubscribe`, subscription volume dashboard, and sender/domain blocklist. |
| **SEC-07** | P0 | D | Zero telemetry / third-party analytics SDKs. Diagnostics export is user-triggered, local, and redacted. |
| **SEC-08** | P0 | P | Harden local SQLite, attachment sandbox paths (prevent path traversal on `filename`), and App Group IPC boundaries. |
| **SEC-09** | P0 | P | Network transparency panel listing every outbound endpoint type (Mail servers, OAuth, AI providers, Update feed, Optional Receipts). |
| **RCP-01..05** | P2 | D/P | Optional, off-by-default outgoing open tracking & standard `Disposition-Notification-To` receipts. Requires opaque random tokens, privacy proxy filtering (e.g., Apple Mail Privacy Protection), explicit user notice, configurable retention, and never claiming an unseen pixel means "unread". |

### 6.12 Appearance, Accessibility, Data & Licensing (`UX`, `DAT`, `LIC`)
| ID | Pri | Tag | Requirement |
|---|---|---|---|
| **UX-01..06** | P0/P1 | D/P | Native Light/Dark/System themes + optional Glass/accent themes; keyboard navigation & shortcut presets (`MacMail`, `Gmail`, `Outlook`, `Apple Mail`, `Superhuman`, Custom); full VoiceOver accessibility, logical focus ring, Reduced Motion support, localization, and consistent loading/empty/offline/auth-expired/error states. |
| **DAT-01..05** | P0/P1 | D/P | SQLite + FTS5 local cache (`mail.sqlite` in App Group container); storage usage breakdown by account; pause/resume sync & `VACUUM` compaction; atomic account purge deleting Keychain items, SQLite rows, FTS entries, attachments, embeddings, and pending outbox/MCP grants. |
| **LIC-01..02** | P3 | D/P | Deferred out of MVP. If commercialized later, decouple entitlement verification completely from mailbox contents. |

---

## 7. Non-Functional Requirements & Engineering Targets

| Category | Target / Constraint |
|---|---|
| **Warm Launch** | `< 2.0 s` to interactive cached inbox on Apple Silicon without waiting for network sync. |
| **Local Search Latency** | `< 200 ms` p95 first results on 100,000 cached messages in SQLite FTS5. |
| **UI Frame Budget** | Zero main-thread blocking for MIME parsing, HTML sanitization, SQLite writes, or network/AI I/O (`Swift 6` strict concurrency actors). |
| **Sync Resilience** | Per-account serialized mutation queue, bounded concurrent account syncs, exponential backoff, `UIDVALIDITY` reset recovery, wake-from-sleep reconciliation. |
| **Outbox Correctness** | Zero duplicate sends on ambiguous SMTP failures (`Unknown` state requires provider Sent-folder reconciliation before retry). |
| **Security Isolation** | Zero cross-account leakage in UI, search, AI retrieval, Widgets, Rules, or MCP; zero unapproved agent sends. |

---

## 8. Phased Delivery Roadmap

1. **Phase 0 — Architecture & Foundation:** Extract modular SwiftPM packages (`MailCore`, `MailStorage`, `MailTransport`, `MailSecurity`), set up App Group container, SQLite/GRDB + FTS5 schema & migrations, and unit/MIME fixture harness.
2. **Phase 1 — Core Mail (P0):** Multi-account sync engine (IMAP + Graph + Gmail), normalized thread store, virtualized 3-pane UI, sanitized `WKWebView` reader, rich composer + durable drafts + Outbox, local FTS5 + remote search, Keychain & account purge (`T01`–`T05`, `T12`, `T23`, `T26`).
3. **Phase 2 — Productivity & Rules (P1):** Chat/Classic toggle, smart tabs, Screener, Snooze, Follow-up (`Waiting on Them`), Undo-Send, Send Later, Signatures/Templates, Deterministic Rules with dry-run & idempotency, Unsubscribe/Phishing checks (`T06`–`T11`).
4. **Phase 3 — Native macOS Surfaces (P1/P2):** Live `MailWidgets`, Dock/Menu Bar, `UNUserNotificationCenter` OTP/quick-reply, Notch HUD + non-notch fallback, Shortcut presets, VoiceOver audit (`T21`, `T22`, `T25`).
5. **Phase 4 — AI Assistant (P2):** `ModelProvider` adapters (Apple `FoundationModels`, Ollama, LM Studio, OpenAI, Anthropic, OpenRouter), grounded Retrieval-to-Response with citations, Thread summaries, Style profiles, Translation (`T13`, `T27`).
6. **Phase 5 — MCP Server & Approvals (P2):** `--mcp` stdio server, `AgentToolbox`, per-account scopes, OTP/reset-link redaction, `ApprovalGateway` with payload-hash binding & >25 bulk threshold, audit log & undo (`T14`–`T20`).
7. **Phase 6 — Expansion (P3):** Overnight Autopilot (`--agent` LaunchAgent + morning review), `MCPClient` (Linear/Notion), CloudKit preferences sync, optional Read Receipts (`T24`), EML/MBOX archival tools.

---

## 9. Acceptance Test Matrix Traceability

All 28 verification scenarios (`T01`–`T28`) defined in [bytemail_agent_specification.md §13](../bytemail_agent_specification.md#L683-L715) serve as release-gate integration tests, mapped across phases:
- **P0 Gate:** `T01`, `T02`, `T03`, `T04`, `T05`, `T12`, `T23`, `T25`, `T26`, `T28`
- **P1 Gate:** `T06`, `T07`, `T08`, `T09`, `T10`, `T11`, `T22`
- **P2 Gate:** `T13`, `T14`, `T15`, `T16`, `T17`, `T18`, `T19`, `T20`, `T21`, `T27`
- **P3 Gate:** `T24`

---

## 10. Open Product & Technical Decisions

| # | Decision | Options | Recommended Default |
|---|---|---|---|
| **D1** | **Minimum macOS Target** | Keep `macOS 26.0` (current repo) vs `macOS 14.0+` with `#available(macOS 26, *)` for Glass/`FoundationModels`. | Evaluate user distribution need: `macOS 15.0+` (or `14.0+`) maximizes reach with `#available` guards for macOS 26 APIs; keep `26.0` only if targeting Tahoe+ exclusively. |
| **D2** | **Bundled App Sandbox** | App Sandbox ON (Mac App Store ready) vs Hardened Runtime Non-Sandboxed (Developer ID + Sparkle). | Hardened Runtime + App Sandbox ON if possible; verify stdio `--mcp` invocation and `NSAllowsLocalNetworking` for Ollama/LM Studio. |
| **D3** | **OAuth Client IDs** | User-supplied dev keys (current `Info.plist`/prefs) vs registered production OAuth apps (Google CASA verification + Microsoft Entra app). | Register dedicated production OAuth apps prior to public beta; keep user-override support for OSS/dev builds. |
| **D4** | **Read Receipt Endpoint** | Omit vs deploy minimal privacy-preserving open-pixel relay. | Defer to Phase 6; strictly opt-in if built. |

---

*See [Low-Level-Architecture.md](./Low-Level-Architecture.md) for package breakdown, third-party dependencies, SQLite DDL, service protocols, security boundaries, and concurrency design.*
