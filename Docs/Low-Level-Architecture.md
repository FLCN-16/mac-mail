# MacMail — Low-Level Technical Architecture & Package Specification

**Document Version:** 1.0  
**Date:** 2026-11-27  
**Companion PRD:** [PRD.md](./PRD.md)  
**Target Platform:** macOS (`arm64` Apple Silicon primary, Swift 6.2 strict concurrency)

---

## 1. System Context & Multi-Process Topology

Like ByteMail's observed runtime layout (`ByteMail.app` + WidgetKit extension + `--mcp` stdio mode + `--agent` LaunchAgent), MacMail operates as a **multi-process, single-store local system** sharing an App Group container.

```mermaid
flowchart LR
    subgraph External["External Processes & Services"]
        EXT_AI["External MCP Client<br/>(Claude / Cursor / CLI)"]
        MAIL_SRV["Mail Providers<br/>(IMAP/SMTP, JMAP, Gmail, MS Graph)"]
        LLM_LOC["Local LLMs<br/>(Ollama / LM Studio)"]
        LLM_CLD["Cloud LLMs<br/>(OpenAI / Anthropic / OpenRouter)"]
    end

    subgraph AppGroup["App Group Container (group.com.example.macmail)"]
        SQLITE[("mail.sqlite<br/>SQLite WAL + FTS5")]
        BLOBS[("Attachments &<br/>Inline Blobs")]
        SOCK["Local IPC<br/>(Darwin Notify + Unix Socket / SQLite Queue)"]
    end

    subgraph Keychain["macOS Keychain (Data Protection / Generic Password)"]
        KC["OAuth Refresh Tokens,<br/>App Passwords, AI API Keys"]
    end

    subgraph Processes["MacMail Binaries"]
        APP["MacMail.app (GUI)<br/>SwiftUI + AppKit Notch/HUD"]
        WIDGET["MailWidgets.appex<br/>(WidgetKit Read-Only)"]
        MCP_PROC["MacMail --mcp<br/>(stdio JSON-RPC Server)"]
        AGENT_PROC["MacMail --agent<br/>(LaunchAgent / 5-min Tick)"]
    end

    EXT_AI <-->|"stdin/stdout JSON-RPC"| MCP_PROC
    MCP_PROC <-->|"WAL Read/Write"| SQLITE
    MCP_PROC <-->|"Approval Request / Wakeup"| SOCK
    SOCK <-->|"In-App Approval Modal"| APP

    APP <-->|"WAL Read/Write"| SQLITE
    APP <-->|"Files"| BLOBS
    APP <-->|"SecItem"| KC
    APP <-->|"Direct TLS"| MAIL_SRV
    APP <-->|"Opt-in"| LLM_LOC
    APP <-->|"Opt-in TLS"| LLM_CLD

    WIDGET -->|"WAL Read-Only Snapshot"| SQLITE
    AGENT_PROC <-->|"WAL Read/Write"| SQLITE
    AGENT_PROC <-->|"SecItem"| KC
    AGENT_PROC <-->|"Sync / Autopilot / Snooze"| MAIL_SRV
    AGENT_PROC <-->|"Opt-in"| LLM_LOC
```

### 1.1 Process Roles & Lifecycle

| Process / Entry Point | Launch Mechanism | Responsibilities | Permissions / Sandbox Notes |
|---|---|---|---|
| **`MacMail.app`** (GUI) | User launch / `mailto:` / `macmail://` URL | Main 3-pane UI, Composer, WebKit reader, Notch HUD (`NotchPanel`), OAuth `ASWebAuthenticationSession`, `ApprovalGateway` UI, live IMAP `IDLE`, Outbox dispatch. | App Group + Network Client + Keychain + optional Contacts/Calendar/Speech. |
| **`MailWidgets.appex`** | WidgetKit daemon | Renders Accounts, Inbox, and Unread timelines from `mail.sqlite` (read-only WAL mode). | Read-only App Group access; zero direct network or Keychain access. |
| **`MacMail --mcp`** | Spawned via `stdin`/`stdout` by external MCP client (or dedicated `MacMailMCP` helper) | Serves stdio MCP protocol (`AgentToolbox`). Reads/writes scoped SQLite data; enqueues approval requests via `agent_requests` + notifies GUI app over Darwin Notification / UNIX domain socket. | Never pops UI directly; headless; strictly enforces per-account grants and redacts OTPs. |
| **`MacMail --agent`** | `launchd` `LaunchAgent` (`StartInterval = 300`, 5 min) | Reconciles due Snoozes/Follow-ups/Scheduled Sends when GUI is closed, runs incremental sync, executes Overnight Autopilot draft generation inside configured quiet hours. | Exits cleanly after tick; respects macOS Energy/Low Power Mode; acquires advisory SQLite lock to avoid colliding with live GUI sync. |

---

## 2. SwiftPM Package Architecture & Dependency Graph

To replace the current monolithic target layout (`MacMail` app + single-file `MailCore`) with a clean, testable architecture analogous to ByteMail's embedded `MailEngine`—but cleanly decoupled—the codebase is organized into **8 local Swift packages** under `Packages/` plus thin executable targets.

```mermaid
flowchart BT
    CORE["MailCore<br/>(Domain Models, Protocols, Errors)"]
    SEC["MailSecurity<br/>(Keychain, HTML Sanitizer, Redactor, Crypto)"]
    STORE["MailStorage<br/>(GRDB SQLite, FTS5, Blobs, Migrations)"]
    TRANS["MailTransport<br/>(IMAP, SMTP, JMAP, Graph, OAuth)"]
    SYNC["MailSync<br/>(SyncActors, Threading, Outbox, Search)"]
    AUTO["MailAutomation<br/>(Rules, Snooze, FollowUp, Screener, Autopilot)"]
    AI["MailAI<br/>(ModelProviders, RAG, Summaries, WritingProfile)"]
    MCP["MailMCP<br/>(MCPServer, AgentToolbox, ApprovalGateway, MCPClient)"]
    APP["MacMail App + Agent + Notch"]
    WDG["MailWidgets Extension"]

    SEC --> CORE
    STORE --> CORE
    STORE --> SEC
    TRANS --> CORE
    TRANS --> SEC
    SYNC --> CORE
    SYNC --> STORE
    SYNC --> TRANS
    AUTO --> CORE
    AUTO --> STORE
    AUTO --> SYNC
    AI --> CORE
    AI --> STORE
    AI --> SEC
    MCP --> CORE
    MCP --> STORE
    MCP --> SEC
    MCP --> SYNC
    MCP --> AUTO

    APP --> CORE
    APP --> SEC
    APP --> STORE
    APP --> TRANS
    APP --> SYNC
    APP --> AUTO
    APP --> AI
    APP --> MCP

    WDG --> CORE
    WDG --> STORE
```

### 2.1 Local Package Inventory & Responsibilities

| Package | Key Public Types & Protocols | External Dependencies |
|---|---|---|
| **`MailCore`** | `Account`, `Identity`, `Mailbox`, `Message`, `Thread`, `Attachment`, `Draft`, `OutboxJob`, `Rule`, `Snooze`, `FollowUp`, `Promise`, `AgentGrant`, `PendingApproval`, `ActivityEvent`, `SearchQuery` AST, `MailError` | None (pure `Foundation`, `Sendable`) |
| **`MailSecurity`** | `CredentialVault` (Keychain), `HTMLSanitizer` (DOM/CSS whitelist, pixel/tracker removal), `HTMLEntityDecoder` & `HTMLToPlainText` converter, `QuotedHistoryParser`, `URLSanitizer` (strips `utm_*`, `fbclid`, Punycode/homograph checker), `AuthHeaderParser` (SPF/DKIM/DMARC), `SensitiveContentRedactor` (OTP/reset link scrubber for AI/MCP), `PayloadHasher` (canonical SHA-256) | `SwiftSoup` (HTML DOM, or zero-dep `libxml2`), `CryptoKit` |
| **`MailStorage`** | `DatabaseManager` (GRDB `DatabasePool` WAL), `Migrator` (versioned DDL), `MessageRepository`, `ThreadRepository`, `DraftRepository`, `OutboxRepository`, `RuleRepository`, `AgentRepository`, `FTSIndexService`, `AttachmentBlobStore` (path-traversal-safe content-addressed blobs & `inline_pictures`), `AccountPurger` | `GRDB.swift` |
| **`MailTransport`** | `MailProvider` protocol, `MIMEParser` (`parse`/`walk` recursive multipart, RFC 2047 header decoding, `quoted-printable`/`base64`, charset transcoding, `text/calendar` & `cid:` extraction), `IMAPTransport` (wrapping `SwiftMail` / `swift-nio-imap` with `IDLE`/`CONDSTORE`), `SMTPTransport`, `GmailAdapter` (XOAUTH2 + Gmail REST optional labels/drafts), `GraphTransport` (MS Graph delta + chunked >3 MB upload), `JMAPTransport` (RFC 8620/8621), `OAuthCoordinator` (`ASWebAuthenticationSession` PKCE + MS Device Code + token refresh lock) | `Cocoanetics/SwiftMail` (`swift-nio`, `swift-nio-imap`, `swift-nio-ssl`), `AuthenticationServices` |
| **`MailSync`** | `SyncCoordinator` (actor orchestrating bounded account syncs), `MailboxSyncActor` (per-account serialized `UIDVALIDITY` + incremental delta + threading), `ThreadBuilder` (`References`/`In-Reply-To`/Gmail `X-GM-THRID`), `OutboxActor` (UndoWindow, Scheduled, Queued, Sending, Sent, Failed, Unknown + Sent-folder reconciliation), `HybridSearchService` (FTS5 + remote fallback + dedup), `MimeImportExport` (`.eml`/`.mbox`) | `MailCore`, `MailStorage`, `MailTransport`, `MailSecurity` |
| **`MailAutomation`** | `RuleEngine` (deterministic condition tree evaluation + dry-run + `(ruleId, version, msgId)` idempotency), `ScreenerService` (first-time sender check, newsletter/OTP bypass), `ScheduleReconciler` (snooze wake & follow-up reply detection), `AutopilotRunner` (overnight window check, triage + draft-only reply synthesis), `ICSParser` | `EventKit` (optional calendar) |
| **`MailAI`** | `ModelProvider` protocol (`capabilities`, `generate`), `AppleIntelligenceAdapter` (`FoundationModels`), `OpenAICompatibleAdapter` (`OpenAI`, `OpenRouter`, `Ollama`, `LMStudio`), `AnthropicAdapter`, `AssistantOrchestrator` (RAG + citation validation), `ThreadSummarizer`, `WritingProfileService`, `TranslationService`, `PromiseExtractor` | `FoundationModels`, `Translation`, `Speech`, `AVFoundation` |
| **`MailMCP`** | `MCPServerRunner` (`--mcp` stdio loop), `AgentToolbox` (26+ schema-validated tools), `ApprovalGateway` (policy engine, >25 bulk threshold, cumulative budget, `agent_trust_replies`, SHA-256 payload binding), `ApprovalIPCClient` / `ApprovalIPCServer` (Darwin notify + App Group UNIX socket), `MCPClientManager` (outbound Notion/Linear connectors) | `modelcontextprotocol/swift-sdk` (or `swift-nio` stdio JSON-RPC) |

---

## 3. Third-Party Swift Packages & Apple Frameworks

### 3.1 Existing Pinned Dependencies (from `Package.resolved`)
The workspace already resolves:
- **`Cocoanetics/SwiftMail`** (`rev 17e85ded`) — Provides `IMAPServer`, `SMTPServer`, `Email`, `Attachment`, `AddressParser`, `XOAUTH2`.
  - Transitive dependencies already resolved: `swift-nio` (2.105.2), `swift-nio-imap`, `swift-nio-ssl` (2.37.8), `swift-nio-http2`, `swift-nio-extras`, `swift-crypto` (5.2.0), `swift-certificates`, `swift-asn1`, `swift-log`, `swift-service-lifecycle`, `swift-async-algorithms`, `swift-collections`, `swift-system`, `SwiftCross`.
  - **Engineering Action:** Audit `SwiftMail` for `IDLE` push, `CONDSTORE`/`MODSEQ`, Gmail `X-GM-THRID`/`X-GM-LABELS`, and large attachment streaming. Extend or drop down to `swift-nio-imap` directly inside `MailTransport` where `SwiftMail` lacks extension support.

### 3.2 Recommended Additional Swift Packages

> **Reference Note (`[RE]`):** Static inspection of ByteMail (`1.9.71`) shows no separately linked third-party MIME parser or HTML viewer—it implements a custom pure-Swift MIME parser (`MailEngine`: `MIME.swift`, `HTMLEntities.swift`, `InlineImages.swift`, `RemoteImages.swift`) paired with system `WebKit`. MacMail follows that same lean pattern for MIME (`MailTransport.MIMEParser` extending or complementing `SwiftMail`) while optionally adding `SwiftSoup` for deterministic untrusted-HTML DOM sanitization.

| Package | Purpose | License | Rationale |
|---|---|---|---|
| **`groue/GRDB.swift`** | SQLite wrapper, `DatabasePool` (WAL concurrent reads + serialized writes), migrations, FTS5 support | MIT | Industry standard for Swift + SQLite. `DatabasePool` allows `MailWidgets` and UI read queries to run concurrently with `MailSync` background writes without `SQLITE_BUSY` stalls. |
| **`scinfu/SwiftSoup`** | HTML DOM parser/cleaner (optional if using Apple `libxml2` directly) | MIT | Simplifies deterministic `MailSecurity.HTMLSanitizer` (cannot sanitize untrusted HTML with regex). Strips `<script>`, `<iframe>`, `<form>`, `on*` handlers, and tracking pixels. |
| **`modelcontextprotocol/swift-sdk`** | Official Swift MCP server/client SDK | MIT | Standards-compliant JSON-RPC 2.0 over stdio/SSE for `MailMCP` (`MCPServer` + `MCPClient`), replacing hand-rolled framing. |
| **`sparkle-project/Sparkle`** | Auto-updater for non-App-Store macOS distribution | MIT | Matches ByteMail's update mechanism (`Sparkle.framework`) if distributed via Developer ID outside the Mac App Store. |

### 3.3 Apple System Frameworks

| Framework | Usage | Availability / Linking |
|---|---|---|
| `SwiftUI` + `AppKit` | 3-pane UI, `NSWindow`/`NSPanel` for Notch HUD (`NotchPanel`), `NSAttributedString` rich text | Core macOS |
| `WebKit` (`WKWebView`) | Sandboxed HTML email rendering with `WKContentRuleList` blocking remote loads | Core macOS |
| `AuthenticationServices` | `ASWebAuthenticationSession` for Google PKCE & OAuth flows | Core macOS |
| `Security` (`SecItem*`) | Keychain storage for OAuth refresh tokens, app passwords, AI API keys | Core macOS |
| `CryptoKit` | PKCE SHA-256, `payloadHash`, content-addressed attachment IDs | Core macOS |
| `WidgetKit` | `MailWidgets` Accounts, Inbox, Unread desktop widgets | Core macOS |
| `UserNotifications` | Interactive notifications, OTP copy actions, non-notch fallback | Core macOS |
| `Contacts` + `EventKit` | Autocomplete, `find_contacts`, calendar availability & invite actions | Core macOS (permission-gated) |
| `FoundationModels` | On-device Apple Intelligence drafting/summarization | macOS 26+ (or weak-linked with `#available`) |
| `Translation` | On-device message translation (`RD-09`) | macOS 15+ (`#available`) |
| `Speech` + `AVFoundation` | Voice input (`Control-Option-Space` / `NotchVoice`) | Core macOS (permission-gated) |
| `CloudKit` | Optional encrypted private database sync for rules/signatures/settings (`ACC-08`) | Optional entitlement |

---

## 4. Low-Level Storage Design (SQLite WAL + FTS5)

Database path: `<AppGroupContainer>/Library/Application Support/MacMail/mail.sqlite`  
Pragmas on every connection:
- `PRAGMA journal_mode = WAL;`
- `PRAGMA foreign_keys = ON;`
- `PRAGMA synchronous = NORMAL;`
- `PRAGMA busy_timeout = 5000;`
- `PRAGMA temp_store = MEMORY;`

### 4.1 Core Schema DDL

```sql
-- 1. Accounts & Identities
CREATE TABLE accounts (
    id TEXT PRIMARY KEY,
    provider TEXT NOT NULL,              -- 'gmail' | 'outlook' | 'icloud' | 'yahoo' | 'fastmail' | 'imap' | 'jmap' | 'local'
    display_name TEXT NOT NULL,
    email TEXT NOT NULL,
    color_rgb INTEGER NOT NULL DEFAULT 4359668,
    credential_ref TEXT NOT NULL,        -- Keychain item account key (NEVER raw secret)
    smtp_credential_ref TEXT,
    oauth_client_id TEXT,
    imap_host TEXT, imap_port INTEGER, imap_tls TEXT,
    smtp_host TEXT, smtp_port INTEGER, smtp_tls TEXT,
    jmap_session_url TEXT,
    include_in_unified INTEGER NOT NULL DEFAULT 1,
    enabled INTEGER NOT NULL DEFAULT 1,
    capabilities_json TEXT NOT NULL DEFAULT '{}',
    sync_status TEXT NOT NULL DEFAULT 'idle',
    last_sync_error TEXT,
    created_at REAL NOT NULL,
    updated_at REAL NOT NULL
);

CREATE TABLE identities (
    id TEXT PRIMARY KEY,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    address TEXT NOT NULL,
    display_name TEXT NOT NULL,
    signature_id TEXT,
    is_default INTEGER NOT NULL DEFAULT 0,
    verified INTEGER NOT NULL DEFAULT 1,
    UNIQUE(account_id, address)
);

-- 2. Folders / Labels & Sync Checkpoints
CREATE TABLE mailboxes (
    id TEXT PRIMARY KEY,
    account_id TEXT REFERENCES accounts(id) ON DELETE CASCADE, -- NULL only for local archive folders
    provider_id TEXT NOT NULL,           -- IMAP folder path, Gmail label ID, Graph folder ID
    name TEXT NOT NULL,
    role TEXT,                           -- 'inbox' | 'sent' | 'drafts' | 'archive' | 'trash' | 'spam' | 'custom' | 'label'
    parent_id TEXT REFERENCES mailboxes(id) ON DELETE SET NULL,
    uid_validity INTEGER,
    highest_modseq INTEGER,
    sync_cursor TEXT,                    -- Graph deltaLink, JMAP state, or HistoryId
    unread_count INTEGER NOT NULL DEFAULT 0,
    total_count INTEGER NOT NULL DEFAULT 0,
    sort_order INTEGER NOT NULL DEFAULT 0,
    updated_at REAL NOT NULL,
    UNIQUE(account_id, provider_id)
);

-- 3. Threads & Messages
CREATE TABLE threads (
    id TEXT PRIMARY KEY,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    provider_thread_id TEXT,             -- Gmail X-GM-THRID / Graph conversationId / JMAP threadId
    normalized_subject TEXT NOT NULL,
    participant_summary_json TEXT NOT NULL DEFAULT '[]',
    snippet TEXT NOT NULL DEFAULT '',
    latest_message_at REAL NOT NULL,
    message_count INTEGER NOT NULL DEFAULT 1,
    unread_count INTEGER NOT NULL DEFAULT 0,
    is_flagged INTEGER NOT NULL DEFAULT 0,
    is_pinned INTEGER NOT NULL DEFAULT 0,
    is_muted INTEGER NOT NULL DEFAULT 0,
    has_attachments INTEGER NOT NULL DEFAULT 0,
    category TEXT NOT NULL DEFAULT 'primary', -- 'primary' | 'updates' | 'promotions'
    category_override INTEGER NOT NULL DEFAULT 0,
    needs_reply INTEGER NOT NULL DEFAULT 0,
    waiting_on_them INTEGER NOT NULL DEFAULT 0,
    display_mode_override TEXT           -- NULL ('auto') | 'chat' | 'classic'
);
CREATE INDEX idx_threads_account_date ON threads(account_id, is_pinned DESC, latest_message_at DESC);
CREATE INDEX idx_threads_provider_tid ON threads(account_id, provider_thread_id);

CREATE TABLE messages (
    id TEXT PRIMARY KEY,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
    provider_message_id TEXT,            -- Graph id / JMAP id / Gmail msg id
    internet_message_id TEXT,            -- RFC 5322 Message-ID
    in_reply_to TEXT,
    references_json TEXT NOT NULL DEFAULT '[]',
    from_name TEXT,
    from_address TEXT NOT NULL,
    reply_to_json TEXT NOT NULL DEFAULT '[]',
    to_json TEXT NOT NULL DEFAULT '[]',
    cc_json TEXT NOT NULL DEFAULT '[]',
    bcc_json TEXT NOT NULL DEFAULT '[]',
    subject TEXT NOT NULL DEFAULT '',
    snippet TEXT NOT NULL DEFAULT '',
    text_body TEXT,                      -- Decoded plain text (also indexed in FTS5)
    html_body_sanitized TEXT,            -- Cached sanitized HTML (or blob ref for huge bodies)
    raw_source_blob_ref TEXT,            -- Optional path in blob store
    auth_results_json TEXT,              -- Parsed SPF / DKIM / DMARC
    list_unsubscribe TEXT,
    is_unread INTEGER NOT NULL DEFAULT 1,
    is_flagged INTEGER NOT NULL DEFAULT 0,
    is_draft INTEGER NOT NULL DEFAULT 0,
    has_attachments INTEGER NOT NULL DEFAULT 0,
    byte_size INTEGER NOT NULL DEFAULT 0,
    sent_at REAL,
    received_at REAL NOT NULL
);
CREATE INDEX idx_messages_thread ON messages(thread_id, received_at ASC);
CREATE INDEX idx_messages_rfc_id ON messages(account_id, internet_message_id);

CREATE TABLE mailbox_memberships (
    message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
    mailbox_id TEXT NOT NULL REFERENCES mailboxes(id) ON DELETE CASCADE,
    provider_uid INTEGER,                -- IMAP UID
    uid_validity INTEGER,
    flags_bitmask INTEGER NOT NULL DEFAULT 0,
    change_version INTEGER NOT NULL DEFAULT 1,
    PRIMARY KEY (message_id, mailbox_id)
);
CREATE INDEX idx_membership_mailbox_uid ON mailbox_memberships(mailbox_id, provider_uid);

CREATE TABLE attachments (
    id TEXT PRIMARY KEY,
    message_id TEXT REFERENCES messages(id) ON DELETE CASCADE,
    draft_id TEXT REFERENCES drafts(id) ON DELETE CASCADE,
    filename TEXT NOT NULL,              -- Sanitized single-segment display name
    mime_type TEXT NOT NULL,
    byte_size INTEGER NOT NULL DEFAULT 0,
    content_id TEXT,                     -- For inline cid: images
    is_inline INTEGER NOT NULL DEFAULT 0,
    sha256 TEXT,
    local_blob_ref TEXT,                 -- Relative path inside App Group Blob Store
    download_status TEXT NOT NULL DEFAULT 'pending' -- 'pending' | 'downloading' | 'ready' | 'failed'
);

-- 4. Full-Text Search (FTS5)
CREATE VIRTUAL TABLE messages_fts USING fts5(
    message_id UNINDEXED,
    account_id UNINDEXED,
    subject,
    from_text,
    recipients_text,
    body_text,
    attachment_names,
    tokenize = 'unicode61 remove_diacritics 2'
);

-- 5. Composer, Durable Outbox, Signatures & Templates
CREATE TABLE drafts (
    id TEXT PRIMARY KEY,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    identity_id TEXT REFERENCES identities(id) ON DELETE SET NULL,
    thread_id TEXT REFERENCES threads(id) ON DELETE SET NULL,
    kind TEXT,                           -- NULL | 'reply' | 'reply_all' | 'forward'
    server_draft_id TEXT,
    to_json TEXT NOT NULL DEFAULT '[]',
    cc_json TEXT NOT NULL DEFAULT '[]',
    bcc_json TEXT NOT NULL DEFAULT '[]',
    subject TEXT NOT NULL DEFAULT '',
    rich_body_rtf BLOB,                  -- NSAttributedString archived data
    html_body TEXT NOT NULL DEFAULT '',
    plain_body TEXT NOT NULL DEFAULT '',
    origin TEXT NOT NULL DEFAULT 'user', -- 'user' | 'mcp:<client>' | 'autopilot' | 'ai_assist'
    revision INTEGER NOT NULL DEFAULT 1,
    updated_at REAL NOT NULL
);

CREATE TABLE outbox_jobs (
    id TEXT PRIMARY KEY,
    draft_id TEXT NOT NULL REFERENCES drafts(id) ON DELETE CASCADE,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    idempotency_key TEXT NOT NULL UNIQUE,
    payload_snapshot_json TEXT NOT NULL, -- Immutable RFC5322/Graph payload captured at Send/Approval
    payload_hash TEXT NOT NULL,
    status TEXT NOT NULL,                -- 'undo_window' | 'scheduled' | 'queued' | 'sending' | 'sent' | 'failed' | 'unknown'
    undo_until REAL,
    scheduled_at REAL,
    timezone_id TEXT,
    archive_after_send INTEGER NOT NULL DEFAULT 0,
    follow_up_due_at REAL,
    attempt_count INTEGER NOT NULL DEFAULT 0,
    last_error TEXT,
    created_at REAL NOT NULL,
    updated_at REAL NOT NULL
);

CREATE TABLE signatures (
    id TEXT PRIMARY KEY,
    account_id TEXT REFERENCES accounts(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    html_body TEXT NOT NULL,
    plain_body TEXT NOT NULL,
    updated_at REAL NOT NULL
);

CREATE TABLE templates (
    id TEXT PRIMARY KEY,
    account_id TEXT REFERENCES accounts(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    subject_template TEXT NOT NULL DEFAULT '',
    body_template TEXT NOT NULL,
    updated_at REAL NOT NULL
);

-- 6. Productivity: Screener, Snoozes, Follow-Ups, Promises, Rules, Autopilot
CREATE TABLE sender_policies (
    id TEXT PRIMARY KEY,
    account_id TEXT REFERENCES accounts(id) ON DELETE CASCADE,
    address_or_domain TEXT NOT NULL,
    scope TEXT NOT NULL,                 -- 'address' | 'domain'
    screener_state TEXT NOT NULL,        -- 'pending' | 'allowed' | 'blocked'
    display_mode_override TEXT,          -- NULL | 'chat' | 'classic'
    always_load_images INTEGER NOT NULL DEFAULT 0,
    updated_at REAL NOT NULL,
    UNIQUE(account_id, scope, address_or_domain)
);

CREATE TABLE snoozes (
    id TEXT PRIMARY KEY,
    thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    wake_at REAL NOT NULL,
    timezone_id TEXT NOT NULL,
    original_mailbox_id TEXT,
    status TEXT NOT NULL DEFAULT 'active', -- 'active' | 'woken' | 'canceled'
    created_at REAL NOT NULL
);

CREATE TABLE reminders (
    id TEXT PRIMARY KEY,
    thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    outbound_message_id TEXT,
    due_at REAL NOT NULL,
    qualifying_policy TEXT NOT NULL DEFAULT 'any_external_reply',
    status TEXT NOT NULL DEFAULT 'active', -- 'active' | 'triggered' | 'resolved_by_reply' | 'canceled'
    created_at REAL NOT NULL
);

CREATE TABLE promises (
    id TEXT PRIMARY KEY,
    thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
    message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    owner TEXT NOT NULL,                 -- 'me' | 'them'
    description TEXT NOT NULL,
    due_at REAL,
    status TEXT NOT NULL DEFAULT 'open', -- 'open' | 'done' | 'dismissed'
    created_at REAL NOT NULL
);

CREATE TABLE rules (
    id TEXT PRIMARY KEY,
    account_scope_json TEXT NOT NULL,    -- List of account IDs or ['*']
    name TEXT NOT NULL,
    condition_tree_json TEXT NOT NULL,
    actions_json TEXT NOT NULL,
    sort_order INTEGER NOT NULL,
    stop_processing INTEGER NOT NULL DEFAULT 0,
    enabled INTEGER NOT NULL DEFAULT 1,
    version INTEGER NOT NULL DEFAULT 1,
    updated_at REAL NOT NULL
);

CREATE TABLE rule_executions (
    rule_id TEXT NOT NULL REFERENCES rules(id) ON DELETE CASCADE,
    rule_version INTEGER NOT NULL,
    message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
    outcome TEXT NOT NULL,               -- 'matched_applied' | 'skipped' | 'failed'
    error_text TEXT,
    executed_at REAL NOT NULL,
    PRIMARY KEY (rule_id, rule_version, message_id)
);

-- 7. AI Metadata & Writing Profiles
CREATE TABLE summaries (
    thread_id TEXT PRIMARY KEY REFERENCES threads(id) ON DELETE CASCADE,
    message_count_at_gen INTEGER NOT NULL,
    summary_markdown TEXT NOT NULL,
    action_items_json TEXT NOT NULL DEFAULT '[]',
    model_id TEXT NOT NULL,
    updated_at REAL NOT NULL
);

CREATE TABLE writing_profiles (
    account_id TEXT PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
    tone_summary TEXT NOT NULL,
    greeting_patterns_json TEXT NOT NULL DEFAULT '[]',
    signoff_patterns_json TEXT NOT NULL DEFAULT '[]',
    sample_count INTEGER NOT NULL DEFAULT 0,
    updated_at REAL NOT NULL
);

CREATE TABLE autopilot_items (
    id TEXT PRIMARY KEY,
    thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    action_type TEXT NOT NULL,           -- 'filed_newsletter' | 'set_aside_pitch' | 'flagged_urgent' | 'draft_reply'
    draft_id TEXT REFERENCES drafts(id) ON DELETE SET NULL,
    rationale TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending_review', -- 'pending_review' | 'approved' | 'edited' | 'undone'
    inverse_op_json TEXT,
    created_at REAL NOT NULL
);

-- 8. MCP Grants, Approvals, Trust & Audit Trail
CREATE TABLE agent_grants (
    id TEXT PRIMARY KEY,
    client_name TEXT NOT NULL,
    permitted_account_ids_json TEXT NOT NULL DEFAULT '[]', -- Explicit list; empty = deny all
    scopes_json TEXT NOT NULL DEFAULT '[]',
    enabled INTEGER NOT NULL DEFAULT 1,
    created_at REAL NOT NULL,
    revoked_at REAL
);

CREATE TABLE agent_requests (
    id TEXT PRIMARY KEY,
    grant_id TEXT NOT NULL REFERENCES agent_grants(id) ON DELETE CASCADE,
    action_type TEXT NOT NULL,           -- 'send_draft' | 'create_rule' | 'bulk_mutation' | 'block_sender' | ...
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    target_ref TEXT NOT NULL,
    payload_json TEXT NOT NULL,
    payload_hash TEXT NOT NULL,          -- SHA-256 of canonical payload
    status TEXT NOT NULL DEFAULT 'pending', -- 'pending' | 'approved' | 'rejected' | 'expired' | 'executed'
    expires_at REAL NOT NULL,
    created_at REAL NOT NULL,
    resolved_at REAL
);

CREATE TABLE agent_trust_replies (
    session_id TEXT NOT NULL,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
    recipient_address TEXT NOT NULL,
    granted_at REAL NOT NULL,
    expires_at REAL NOT NULL,
    PRIMARY KEY (session_id, account_id, thread_id, recipient_address)
);

CREATE TABLE agent_activity (
    id TEXT PRIMARY KEY,
    actor TEXT NOT NULL,                 -- 'mcp:<client>' | 'ai_assistant' | 'autopilot' | 'rule:<id>'
    action TEXT NOT NULL,
    account_id TEXT,
    target_refs_json TEXT NOT NULL DEFAULT '[]',
    outcome TEXT NOT NULL,               -- 'success' | 'denied' | 'approval_required' | 'failed'
    redacted_metadata_json TEXT NOT NULL DEFAULT '{}',
    inverse_op_json TEXT,                -- Enables one-click Undo
    reversible_until REAL,
    created_at REAL NOT NULL
);

-- 9. Optional Read Receipts (Off by Default)
CREATE TABLE sent_tracking (
    id TEXT PRIMARY KEY,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    outbound_message_id TEXT NOT NULL,
    opaque_token TEXT NOT NULL UNIQUE,
    open_count INTEGER NOT NULL DEFAULT 0,
    first_opened_at REAL,
    last_opened_at REAL,
    proxy_filtered_count INTEGER NOT NULL DEFAULT 0,
    expires_at REAL NOT NULL
);
```

### 4.2 Account Purge Transaction (`DAT-05`)
Removing an account executes inside a single `DatabasePool.write` transaction followed by filesystem & Keychain cleanup:
1. Revoke all active `agent_grants` referencing `account_id` and mark pending `agent_requests` as `expired`.
2. Delete from `messages_fts WHERE account_id = ?`.
3. `DELETE FROM accounts WHERE id = ?` (cascades to `identities`, `mailboxes`, `threads`, `messages`, `mailbox_memberships`, `attachments`, `drafts`, `outbox_jobs`, `snoozes`, `reminders`, `promises`, `sender_policies`, `autopilot_items`, `agent_trust_replies`, `sent_tracking`).
4. Remove account-scoped attachment blobs directory and any local vector embeddings.
5. Delete `credential_ref` and `smtp_credential_ref` from macOS Keychain (`CredentialVault.delete`).
6. Post Darwin Notification so `MailWidgets` refreshes immediately.

---

## 5. Core Service Protocols & Concurrency Model

All services compile cleanly under **Swift 6 strict concurrency (`-strict-concurrency=complete`)** using structured concurrency and actor isolation:

```swift
// MailTransport
public protocol MailProvider: Sendable {
    func capabilities(for accountId: Account.ID) async throws -> ProviderCapabilities
    func listMailboxes(accountId: Account.ID) async throws -> [Mailbox]
    func sync(accountId: Account.ID, mailbox: Mailbox, cursor: SyncCursor?) async throws -> SyncPage
    func fetchMessageBody(accountId: Account.ID, ref: ProviderMessageRef) async throws -> RawMessagePayload
    func searchRemote(accountId: Account.ID, query: SearchQuery, limit: Int) async throws -> [MessageSummary]
    func applyMutation(accountId: Account.ID, mutation: MailMutation) async throws -> MutationResult
    func send(accountId: Account.ID, envelope: OutboundEnvelope) async throws -> DeliveryResult
}

// MailAI
public protocol ModelProvider: Sendable {
    var id: String { get }
    var isLocal: Bool { get }
    func capabilities() async throws -> ModelCapabilities
    func generateStream(request: ModelRequest) -> AsyncThrowingStream<ModelStreamEvent, Error>
}

// MailMCP
public protocol ApprovalGatewayProtocol: Sendable {
    func evaluate(actor: AgentActor, action: ProposedAction) async throws -> PolicyDecision
    func enqueueApproval(actor: AgentActor, action: ProposedAction) async throws -> PendingApprovalRef
    func executeApproved(requestId: String, currentPayloadHash: String) async throws -> ActionExecutionResult
}
```

### 5.1 Sync & Threading Pipeline (`MailSync`)
- **`SyncCoordinator` (actor):** Maintains a dictionary `[Account.ID: MailboxSyncActor]` so independent accounts sync concurrently (capped at e.g. 4 concurrent network tasks) while mutations/syncs on the *same* account are strictly serialized.
- **IMAP Incremental Sync:**
  1. `SELECT` mailbox -> compare server `UIDVALIDITY` against stored `mailboxes.uid_validity`.
  2. If `UIDVALIDITY` changed: purge stale `mailbox_memberships` for that `mailbox_id`, preserve already-downloaded `messages` matched by `internet_message_id` where safe, and re-index UIDs cleanly without creating duplicates (`T04`).
  3. If `CONDSTORE` supported, fetch `CHANGEDSINCE highest_modseq`; otherwise perform windowed `UID FETCH` + `EXPUNGE` reconciliation.
  4. Commit `messages`, `mailbox_memberships`, `messages_fts`, and updated `sync_cursor` in **one atomic SQLite write transaction**—checkpoint never advances ahead of committed data.
- **Threading (`ThreadBuilder`):**
  - Precedence: (1) Provider native thread ID (`X-GM-THRID`, Graph `conversationId`, JMAP `threadId`), (2) `In-Reply-To` / `References` RFC 5322 header graph union-find, (3) Never merge unrelated messages by normalized subject alone.

---

## 6. Durable Outbox & Ambiguous Delivery State Machine

```mermaid
stateDiagram-v2
    [*] --> UndoWindow: User clicks Send (delay > 0s)
    [*] --> Queued: Delay = 0s or Approved Send
    [*] --> Scheduled: Send Later (future UTC)

    UndoWindow --> Draft: User clicks Undo before undo_until
    UndoWindow --> Queued: undo_until elapsed

    Scheduled --> Draft: User cancels/edits before due
    Scheduled --> Queued: scheduled_at reached (GUI or --agent wake)

    Queued --> Sending: Network & valid OAuth token ready
    Sending --> Sent: Provider 2xx / SMTP 250 OK
    Sending --> Failed: Definite 4xx/5xx SMTP or Graph rejection
    Sending --> Unknown: Timeout / Socket drop after DATA "."

    Failed --> Queued: User triggers Retry
    Unknown --> Sent: Reconciled via Sent folder / Message-ID search
    Unknown --> Failed: Confirmed absent from Sent + user confirmation
    Sent --> [*]
```

**SMTP Idempotency Guard (`T08`):** Before sending, `OutboxActor` generates a deterministic `Message-ID` (`<uuid@domain>`) stored inside `payload_snapshot_json`. If the socket drops after `DATA` and enters `Unknown`, `OutboxActor` **never** auto-resends. Instead, on reconnect it searches the provider's `Sent` mailbox for that `Message-ID`; if found, it transitions cleanly to `Sent`, otherwise surfaces an explicit `"Delivery uncertain — Verify before resending"` banner to the user.

---

## 7. Security, Privacy & MCP Cross-Process Approval Architecture

### 7.1 MIME Parsing, Sanitization & `WKWebView` Rendering Pipeline

Aligned with the observed static architecture of ByteMail (`MailEngine.MIME` + `HTMLMessageView`), MacMail processes every incoming message through a four-stage off-main-thread pipeline before rendering:

```mermaid
flowchart LR
    RAW["1. Raw RFC 5322 Bytes<br/>(IMAP / JMAP / Graph)"] --> MIME["2. MIME.parse & MIME.walk<br/>(Headers, RFC 2047, QP/Base64, Charsets)"]
    MIME --> PARTS["Classified Parts:<br/>text/plain · text/html · text/calendar<br/>attachments · cid: inline images"]
    PARTS --> PREP["3. Viewer Prep (MailSecurity)<br/>HTML->Text fallback · Quoted folding<br/>DOM Sanitizer · Tracker/URL cleaner"]
    PREP --> WKV["4. HTMLMessageView (WKWebView)<br/>JS disabled · WKContentRuleList"]
    PARTS -->|inline_pictures| CID["Custom WKURLSchemeHandler<br/>(cid: -> local blob lookup)"]
    CID --> WKV
    PREP -.->|"Gated by Allow-Images UI"| REM["RemoteImages Loader<br/>(Per-message / sender policy)"]
    REM -.-> WKV
```

1. **Fetch Raw Message (`MailTransport`):** Account sync or on-demand fetch retrieves raw RFC 5322 bytes (or Graph MIME/HTML payload).
2. **Recursive MIME Parsing (`MIME.parse` & `MIME.walk`):**
   - Parse headers, unfold multiline headers, and decode RFC 2047 encoded words (`=?charset?B|Q?...?=`).
   - Recursively walk `multipart/*` boundaries (`mixed`, `alternative`, `related`, `signed`, `encrypted`), decoding `Content-Transfer-Encoding` (`base64`, `quoted-printable`, `7bit`/`8bit`) and transcoding declared charsets (via `CFStringConvertIANACharSetNameToEncoding` -> UTF-8).
   - Classify parts into: `text/plain` body, `text/html` body, `text/calendar` (ICS invite), file attachments (`Content-Disposition: attachment`), and inline images (`Content-ID` / `cid:`).
3. **Viewer Preparation (`MailSecurity`):**
   - **Plain-Text Derivation & Entities:** When `text/plain` is absent (HTML-only mail), derive readable plain text via `HTMLEntityDecoder` + block-level text extraction for snippets, FTS5 indexing, AI context, and `PlainCopy` views.
   - **Quoted History & Link Extraction:** Separate top-level reply content from `>` / `On ... wrote:` / `<blockquote class="gmail_quote">` history (`RD-04`) and extract `List-Unsubscribe` / authentication evidence.
   - **DOM Parse & Sanitization (`SwiftSoup`):** Remove `<script>`, `<noscript>`, `<iframe>`, `<object>`, `<embed>`, `<form>`, `<meta http-equiv="refresh">`, `<base>`, and all `on*` attributes; reject `javascript:`, `vbscript:`, and non-image `data:` URIs.
   - **Tracker & URL Cleaning:** Strip `1x1` / `0x0` hidden tracking pixels (`width<=1 && height<=1`, `display:none`) and clean known tracking query parameters (`utm_*`, `fbclid`, `gclid`, `mc_cid`, `mc_eid`, `igshid`) while preserving signed auth/unsubscribe links.
4. **Sandboxed `WKWebView` Rendering (`HTMLMessageView` + `ThreadView`):**
   - **Zero-Network Inline `cid:` Resolution:** Register a custom `WKURLSchemeHandler` on `WKWebViewConfiguration` (for `cid:` or a rewritten internal `macmail-cid:` scheme) backed by `AttachmentBlobStore` / `inline_pictures`, serving inline images directly from local storage without temp-file exposure or network calls.
   - **Remote Image Gating (`RemoteImages`):** Separate remote `http://`/`https://` image loading behind a `WKContentRuleList` block by default (`T05`), paired with an explicit per-message / per-sender "Load remote images" UI control (`sender_policies.always_load_images`).
   - **Navigation & JS Lockout:** Set `WKWebpagePreferences.allowsContentJavaScript = false` and intercept `decidePolicyFor navigationAction` so links never navigate inside the mail webview—instead displaying a Punycode/hostname phishing check before handing off to the default browser (`SEC-04`).
   - **Companion Views:** Render attachments via `AttachmentViews` (Quick Look + safe download) and inline image zoom/save via `InlinePictureView`.

### 7.2 Cross-Process `--mcp` Approval Flow (`T14`–`T20`)

```mermaid
sequenceDiagram
    participant Client as External AI (Claude/Cursor)
    participant MCP as MacMail --mcp (stdio)
    participant DB as mail.sqlite (WAL)
    participant IPC as Darwin Notify / App Group Socket
    participant GUI as MacMail.app (ApprovalGateway UI)

    Client->>MCP: call send_draft(draftId, revision=3)
    MCP->>DB: Validate grant, account scope, draft origin & revision
    MCP->>MCP: Compute SHA-256 payloadHash(from, to, cc, bcc, subj, body, attachments)
    MCP->>DB: Check agent_trust_replies(session, account, thread, recipients)
    alt Not session-trusted
        MCP->>DB: INSERT agent_requests (status='pending', payload_hash, expires_at)
        MCP->>IPC: Post "com.example.macmail.approval_pending"
        MCP-->>Client: { status: "approval_required", approvalId, sideEffectsExecuted: false }
        IPC->>GUI: Wake Approval Sheet showing exact recipients (incl. BCC), body, attachments
        GUI->>DB: Verify draft revision & payloadHash unchanged; User clicks Approve
        GUI->>DB: UPDATE agent_requests SET status='approved'
        GUI->>Outbox: Enqueue OutboxJob with exact payload_snapshot
    end
```

### 7.3 ATS, Sandbox & Entitlements Hardening
- **Network ATS:** ByteMail's Info.plist uses `NSAllowsArbitraryLoads = true`. MacMail should instead set **`NSAllowsLocalNetworking = true`** (allowing `http://localhost` / `http://127.0.0.1` for Ollama and LM Studio) while enforcing strict ATS HTTPS TLS 1.2+ for all remote connections!
- **Entitlements (`MacMail.entitlements`):**
  - `com.apple.security.app-sandbox` (`true`) — verify `--mcp` & `--agent` compatibility or use Hardened Runtime + App Group (`com.apple.security.application-groups`: `$(TeamIdentifierPrefix)com.example.macmail`).
  - `com.apple.security.network.client` (`true`)
  - `com.apple.security.personal-information.addressbook` (Contacts, optional)
  - `com.apple.security.personal-information.calendars` (EventKit, optional)
  - `com.apple.security.device.audio-input` (Speech/Notch voice, optional)
- **Attachment Path Traversal Guard (`T26`):** `AttachmentBlobStore` strips all directory separators and `..` from untrusted MIME `filename` parameters, writes blobs using UUID/SHA-256 filenames (`blobs/<sha256_prefix>/<uuid>`), and stores only the sanitized basename in `attachments.filename`.

---

## 8. MCP Tool Contract & Policy Matrix

All 26+ tools in `MailMCP.AgentToolbox` validate `agent_grants` and `account_id` ownership server-side on every call:

| Policy Tier | Tool Names | Enforcement Rules |
|---|---|---|
| **Scoped Read** (Auto-allowed for granted accounts; Spam/Trash excluded; OTP/reset links redacted) | `list_accounts`, `list_threads`, `search_messages`, `get_thread`, `get_message`, `find_attachments`, `get_attachment`, `find_people`, `find_contacts`, `list_calendar_events`, `list_drafts`, `list_rules`, `list_promises`, `get_action_status` | Reject any ID belonging to an ungranted account (`T14`) or `spam`/`trash` mailbox (`T17`). `get_attachment` returns text/metadata or bounded preview—never arbitrary host paths. |
| **Scoped Reversible Write** (Audited in `agent_activity` with `inverse_op_json`; bulk >25 escalates to Approval) | `create_draft`, `update_draft`, `delete_draft`, `archive`, `move_threads`, `set_read_state`, `set_flag`, `add_label`, `snooze`, `mute_thread`, `clear_to_reply`, `remind_if_no_reply`, `create_folder`, `mark_done`, `undo_action` | `update_draft` / `delete_draft` strictly require `origin LIKE 'mcp:%'` AND matching `revision`. Cumulative mutation counter tracks sliding window across calls to block >25 split-batch evasion (`T18`). |
| **Explicit In-App Approval Required** | `send_draft`, `create_rule`, `delete_rule`, `remove_label`, `unsubscribe`, `block_sender`, `create_calendar_event`, any mutation >25 threads | Returns `approval_required` immediately with `sideEffectsExecuted: false`. `send_draft` checks `agent_trust_replies` only if recipient set is an exact subset of trusted session addresses on that thread. |
| **Permanently Prohibited** | `delete_message`, `trash_message`, `empty_trash`, `modify_grants` | Tools do not exist in `AgentToolbox`. |

---

## 9. Notch HUD (`NotchPanel`) & UI Windowing Architecture

- **Hardware Detection:** Query `NSScreen.auxiliaryTopLeftArea` / `NSScreen.auxiliaryTopRightArea` (available since macOS 12+) to compute exact physical notch rect (`NotchGeometry`).
- **Fallback Behavior (`T22`):** When `auxiliaryTopLeftArea == nil` (Mac Studio/Mac mini/external non-notch display) or user disables Notch HUD, `NotificationRouter` automatically routes alerts to `UNUserNotificationCenter` with identical quick-reply/OTP-copy actions.
- **AppKit/SwiftUI Bridge:** `NotchPanel: NSPanel` configured with `.nonactivatingPanel`, `.borderless`, `.level = .statusBar + 1`, `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]`, hosting SwiftUI `NotchRootView` states (`collapsed`, `peek`, `expandedReply`, `otpCode`, `sendingProgress`, `voice`, `morningBrief`).
- **Screen-Sharing Guard (`NCH-07`):** Observe `CGDisplayCopyAllDisplayModes` mirroring / `SCShareableContent` / Focus status; suppress sender/body text inside Notch HUD when screen capture or presentation mode is active.

---

## 10. Migration Plan from Current `MacMail` Repository

To evolve the existing `/Users/rishabh-dml/Work/mac-mail` codebase without breaking working flows:
1. **Step 1 (Extract Packages):** Move `MailIdentity`, `CredentialVault`, `IMAP/SMTP/Graph` logic out of `MacMail/Features/Accounts/MailConnection.swift` into `MailCore`, `MailSecurity`, and `MailTransport`.
2. **Step 2 (Introduce `MailStorage`):** Add `GRDB.swift` to `Package.swift`; implement `mail.sqlite` + FTS5 schema; migrate existing `UserDefaults` account list (`linkedMailAccounts`) and `ComposeStore` JSON drafts (`Application Support/MacMail/Composer/messages.json`) via a one-time idempotent startup importer.
3. **Step 3 (Wire `MailSync` & Virtualized Inbox):** Replace the in-memory `fetchInbox` (50-message limit in `LinkedMailViews.swift`) with `MailSync` background syncing + `DatabasePool` value observation (`ValueObservation`) driving `InboxView` and `MailWidgets`.
4. **Step 4 (Replace Plain-Text Reader):** Replace `Text(message.body ?? message.snippet)` with `MailSecurity.HTMLSanitizer` + isolated `WKWebView`.
5. **Step 5 (Add Automation, AI & MCP):** Layer `MailAutomation`, `MailAI` (generalizing `ReplyBar.swift`'s `FoundationModels` call into `ModelProvider`), and `MailMCP` (`--mcp` CLI switch in `MacMailApp.swift` / `@main` entry dispatcher).
