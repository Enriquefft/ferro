# Ferro — Architecture Specification v2.0

> The inbox is a database. The daemon is the server. The command surface is the moat.

See [PHILOSOPHY.md](PHILOSOPHY.md) for the axioms and tenets that drive every decision here.

## 1. System Overview

Ferro treats email not as a transient network view, but as a **local, queryable, scriptable, agent-accessible database**. It solves the "GUI Wall" via a Svelte frontend served from the daemon (and packaged as a Tauri native app for desktop), the "Sync Wall" via an actor-based state machine with JMAP-native semantics, and the "Agent Wall" by exposing the engine as a typed, permissioned command surface reachable via CLI, MCP, library API, and HTTP/WS — agents and humans drive the same operations.

**Core Properties:**
- **Data Portability:** Raw .eml files on disk (Maildir++). If the DB corrupts, emails survive. Accessible by mutt, grep, any Unix tool.
- **Zero Bloat:** <30MB daemon binary, <50MB RAM idle. No Chromium/Electron baseline; Tauri shell adds ~10-20MB and uses the platform webview.
- **Strict Bucketing:** Multi-account silo isolation enforced by physically separate database files per silo.
- **Scriptable:** Every email is a stdin/stdout pipe target. CLI is the first agent surface.
- **Agent-Native:** A typed, permissioned, silo-scoped command surface, exposed via CLI, MCP, and library API. Agents and humans drive the same operations.
- **Engine-Where-Agents-Are:** Local agents (Claude Code, MCP clients, shell scripts) need low-latency, structured access to the email data, which means the engine and storage live somewhere those agents can reach over a local transport (stdio, Unix socket, loopback HTTP). User-controlled infrastructure follows from this constraint, not the other way around. No cloud dependency.
- **JMAP-Shaped, IMAP-First:** JMAP is the mental model and the trait shape. IMAP is the first implementation because that's what the providers we use speak. JMAP adapter ships when a provider needs it.
- **One Frontend Codebase, Two Distribution Forms:** Svelte web client served by the daemon at `localhost:7878`; same code packaged inside a Tauri shell as a native app on Linux/macOS/Windows.

## 2. System Architecture

Ferro is three things:
1. **Engine** — An embeddable Rust library. Works headless with no daemon — agent frameworks, single-shot scripts, and embedded use cases can `use ferro_engine` directly. The engine is the product; everything else is built on it.
2. **Daemon** — A long-running orchestrator that exposes the engine over multiple transports: HTTP/WS for the web frontend, MCP (stdio + SSE) for typed agents, and a CLI binary for shell-based agents and humans. Hosts the event bus, approval queue, agent runtime, and background sync.
3. **Frontends** — Equal citizens of the daemon's HTTP/WS and MCP surfaces. The Svelte web client (in browser or Tauri shell), the CLI, and any MCP-speaking agent are all consumers of the same command surface.

```
┌────────────────────────────────────────────────────────────────┐
│  FRONTENDS (all equal citizens of the command surface)         │
│  Browser → Svelte    │  CLI (ferro)        │  MCP agents       │
│  Tauri  → Svelte     │  Library API        │  Automation rules │
├────────────────────────────────────────────────────────────────┤
│  ferro-daemon (long-running service)                           │
│  HTTP/WS │ MCP stdio+SSE │ event bus │ approval queue          │
├────────────────────────────────────────────────────────────────┤
│  ferro-engine (embeddable library)                             │
│  sync actors │ store │ search │ parser │ crypto                │
├────────────────────────────────────────────────────────────────┤
│  DISK (per-silo databases)                                     │
│  Maildir++ (.eml blobs) │ SQLite/silo │ Tantivy                │
└────────────────────────────────────────────────────────────────┘
```

The browser and the Tauri shell run the **same Svelte frontend code**. Tauri is a packaging layer that bundles the daemon as a sidecar process and renders the same Svelte build inside a platform webview with native chrome.

## 3. Technology Stack

| Component | Technology | Rationale |
|:---|:---|:---|
| **MIME Parsing** | **Rust** (`winnow` combinators) | Zero-copy header slicing, native MIME tree, no FFI boundary. Allocates only for Base64/QP/charset. |
| **IMAP Wire Framing** | **Zig** (static lib, C-ABI) | Streaming byte-level parsing of partial TCP reads. Ring buffer management without allocator overhead. Built when IMAP adapter ships (second priority). |
| **Core Logic & Sync** | **Rust** (Tokio async runtime) | Memory safety for state machines. Async I/O for 20+ concurrent IMAP IDLE connections. |
| **Blob Storage** | **Maildir++** (flat files) | Crash resilience. Data portability. greppable. No lock-in. |
| **Relational Metadata** | **SQLite** (WAL mode) | Battle-tested, zero-config, queryable by external scripts. Foreign keys enforce silo isolation. |
| **Full-Text Search** | **Tantivy** (Rust) | Sub-10ms full-text search across 100k+ emails. Beats SQLite FTS5. |
| **Web Frontend** | **Svelte** (SvelteKit, static export) + **shadcn-svelte** + **Tailwind**, built with **Bun** | Best UX-per-effort ratio in 2026. Smallest bundles. Mature component library. Compiles to static HTML/CSS/JS, bundled into the daemon binary via `include_dir!`. Cross-platform from one codebase. |
| **Native Shell** | **Tauri 2.x** | Wraps the same Svelte build in a platform webview (WebKitGTK/WKWebView/WebView2). Daemon launched as a sidecar process. Native window, menu bar, system tray, notifications. Built-in installer (`tauri-bundler`) and updater. Cross-platform Linux/macOS/Windows from one codebase. |
| **HTML Email Rendering** | `<iframe sandbox="">` inside the Svelte app | The iframe runs no JS, has strict CSP, blocks navigation, and content is sanitized before injection. In Tauri-bundled mode the platform webview's process isolation is the outer layer; in browser-served mode the user's browser provides it. |
| **Agent Protocol** | **MCP** (Model Context Protocol) | Standard protocol for AI agent ↔ tool interaction. Typed tools, sessions. |
| **Outbound Delivery** | **SMTP** (Tokio + rustls) | Native sending with DKIM signing, queue persistence, retry/backoff, bounce handling. |
| **Email Authentication** | **DKIM/SPF/DMARC** | Inbound sender verification. Agents must know if "boss@company.com" is real. |
| **Encryption** | **OpenPGP + Autocrypt** (rPGP) | E2EE as first-class. Crypto provenance critical in an agent world. |
| **AI Inference** | **InferenceProvider trait** | Not embedded. Sidecar model — llama.cpp, Ollama, Claude API, vLLM. Models change every 6 months; the trait doesn't. |
| **Agent SDK** | **ferro-sdk** (Rust + Python) | High-level wrapper over MCP. Build a Ferro agent in ~10 lines. Scaffold CLI. |

## 4. Architecture Tiers (Bottom-Up)

### Tier 0: Parsing — Split by Concern

Two parsers, each in the language that fits:

**MIME Parser — Rust (`ferro-parser`, pure Rust, no FFI):**
- Owns the full MIME tree: multipart walking, nested `message/rfc822`, attachment extraction.
- Zero-copy where it matters: header keys and values are `&[u8]` slices into the input buffer (via `winnow` parser combinators). No allocation for header indexing.
- Allocates where it must: Base64 decoding, Quoted-Printable decoding, charset conversion (ISO-8859-1, Windows-1252, Shift-JIS → UTF-8). ~30% of real email content is truly zero-copy (headers, boundaries); the rest requires transformation.
- Returns a native Rust `MimeTree` — no FFI boundary, no flat array reconstruction, borrow checker enforces lifetime safety.
- **Security hardening:**
  - Max MIME nesting depth: 64 levels (prevents stack overflow on recursive multipart)
  - Max header line length: 998 chars (RFC 2822)
  - Max total header block size: 1MB
  - Max decoded body size per part: 50MB
  - Filename sanitization on `Content-Disposition`: reject `..`, `/`, null bytes, max length
  - Charset allow-list: reject unknown charsets rather than guessing
- **Fuzz target**: AI-generated corpus of 10GB+ corrupted/adversarial email data. Parser must never panic, only return typed errors.

**IMAP Wire Framing — Zig (`zig/imap-framing/`, static C lib via FFI):**
- Built when IMAP adapter is implemented (second priority, not needed for JMAP-first).
- Handles the streaming byte-level state machine: TCP read framing, IMAP literal handling (`{N}\r\n<N bytes>`), continuation parsing, response tokenization.
- This is the legitimate Zig use case: manual memory control over partial reads from a ring buffer, incremental parsing across fragmented TCP segments, no allocator overhead.
- Emits framed IMAP response buffers to Rust. Rust owns protocol state (tagged/untagged responses, command sequencing). Zig only owns byte-level framing.
- Clean boundary: **Rust owns protocol state + MIME structure. Zig owns raw byte framing.**
- Build: compiled with `-Doptimize=ReleaseSafe` (keeps bounds checks — correctness first).

### Tier 1: The Sync Engine (`ferro-sync`, `ferro-jmap`, `ferro-imap`)

The most complex part of the system.

**Protocol Abstraction (MailProvider trait):**
Designed around JMAP semantics. IMAP is adapted *up* to these semantics, not the other way around.

```rust
trait MailProvider: Send + Sync {
    /// Delta sync — returns changes since last known state.
    /// JMAP: Email/changes with state token.
    /// IMAP: synthesized from CONDSTORE/QRESYNC or full resync.
    async fn fetch_deltas(&mut self, since: SyncState) -> Result<Vec<EmailDelta>>;

    /// Push local changes to server.
    async fn push_local_changes(&mut self, pending: Vec<LocalAction>) -> Result<()>;

    /// Real-time push — streams mail events.
    /// JMAP: EventSource SSE.
    /// IMAP: IDLE + polling fallback.
    async fn watch(&mut self, tx: mpsc::Sender<PushEvent>);

    /// Batch operations in one round-trip.
    /// JMAP: native batching.
    /// IMAP: pipelined commands.
    async fn execute_batch(&mut self, ops: Vec<MailOp>) -> Result<BatchResult>;
}
```

**Adapters:** `JmapAdapter` (Fastmail — first implementation target, cleanest protocol), `ImapAdapter` (Gmail, AWS WorkMail, legacy providers — second priority).

**Actor Model:** One `AccountSyncActor` per account as the public boundary, with protocol-dependent internal concurrency. If one provider drops a connection, that actor restarts without affecting other accounts. The actor boundary is the account, not the folder — natural for JMAP's label-based model where one message exists in many mailboxes.

Internal concurrency is protocol-dependent via `SyncStrategy`:
```rust
struct AccountSyncActor {
    account: Account,
    provider: Box<dyn MailProvider>,
    strategy: SyncStrategy,
}

enum SyncStrategy {
    // Single HTTP session, batch requests, server handles concurrency
    Jmap { session: JmapSession },
    // Spawns concurrent sub-tasks per folder, coordinated by parent actor
    Imap { connections: FolderConnectionPool },
}
```

```
JMAP Account Actor              IMAP Account Actor
┌──────────────┐                ┌──────────────────────────┐
│  Single HTTP  │                │  Parent actor             │
│  session      │                │  ├── IDLE task: Inbox     │
│  (batch all)  │                │  ├── IDLE task: Sent      │
│               │                │  ├── IDLE task: Drafts    │
└──────────────┘                │  └── FETCH pool (parallel)│
                                └──────────────────────────┘
```

JMAP: one connection handles everything via batch `Email/changes` + `Mailbox/changes`. IMAP: parent actor spawns a `tokio::JoinSet` of sub-tasks — one IDLE per monitored folder, plus parallel FETCH tasks for sync. Sub-tasks report back via `mpsc` channel. If one folder's IDLE drops, that sub-task restarts. Parent coordinates cross-folder operations without inter-actor messaging. Full per-folder concurrency, no degradation.

**Fast-Resync:** Uses JMAP `sinceState` or IMAP `CONDSTORE`/`QRESYNC` to pull only changed UIDs. Never downloads the full mailbox list.

**Phased Initial Sync:** First sync of a large mailbox (100k+) proceeds in phases:
1. **Envelope fetch** — From, Subject, Date, flags for all messages, newest-first, batched into SQLite. UI is functional within seconds.
2. **Body fetch** — Full message bodies, oldest-unindexed-first, written to Maildir. Fed to the async Tantivy queue.
3. **Attachment/deep index** — Full body indexing, attachment metadata extraction.
Progress surfaced in UI (`Syncing: 45,000 / 102,340`). User can search/read already-synced messages immediately.

**Conflict Resolution:** Server-authoritative for flags/moves. Local changes queued and retried on conflict. JMAP's built-in state tokens make this natural; IMAP conflicts are detected via MODSEQ comparison.

**Outbound Delivery (`ferro-smtp`):**
- Native SMTP client (Tokio + rustls). DKIM signing per-account.
- Persistent send queue in silo SQLite. Exponential backoff on failure.
- Bounce parsing: DSN (Delivery Status Notification) parsed back into the event bus as `SendBounced` events. Agents close their loops.
- The approval queue feeds into the send queue: `SendApproved` → SMTP → `SendSucceeded` / `SendBounced`.

**Inbound Authentication (`ferro-authn`):**
- DKIM signature verification on every inbound message.
- SPF record checking against sender IP (available from Received headers).
- DMARC alignment validation.
- Results stored per-message: `auth_results: { dkim: pass|fail|none, spf: pass|fail|none, dmarc: pass|fail|none }`.
- Exposed in MCP: `ferro_get_message` includes `auth_results`. Agents can filter on `dkim_pass = true`.
- UI surfaces authentication status (verified badge / warning icon).

**Implementation Order:** JMAP first. It's a cleaner protocol (JSON over HTTP, stateless, native delta sync) so the sync engine, store integration, and event bus all get validated against the correct abstraction before IMAP's edge cases pollute the design. Fastmail is the first-class test target. IMAP comes second — by then the MailProvider trait is battle-tested and the IMAP adapter just needs to conform to it.

### Tier 2: The Storage Layer (`ferro-store`)

Three co-located storage systems:

**Blob Storage — Maildir++:**
```
~/Mail/{account_id}/{folder_name}/cur/   # delivered messages
                                  new/   # unprocessed messages
                                  tmp/   # in-flight writes
```
- Raw .eml files on disk. If SQLite corrupts, emails survive.
- Accessible by mutt, grep, rsync, any Unix tool.
- Backup is `rsync ~/Mail/`.

**Relational Store — SQLite (WAL mode), per-silo databases:**
- Global `ferro.db`: account metadata, silo definitions, agent registrations, cross-silo config.
- Per-silo `{silo_name}.db`: folders, messages, flags, sync state. Each silo is a physically separate database file.
- **Silo isolation is physical, not logical.** A query against `business.db` physically cannot return rows from `personal.db`. The daemon never opens a silo database that the requesting agent doesn't have permission to access. No views, no WHERE clauses — file-level separation.
- Maps Message ID to Maildir file path. Tracks `Folders → Messages → Flags`.
- WAL mode for high concurrency (daemon writes, UI reads, agents query — all concurrent).
- **Sync state table** per silo DB: `(account_id, entity_type, state_token, updated_at)`. Supports both JMAP state tokens (one per data type: Email, Mailbox, Thread) and IMAP state (UIDVALIDITY + HIGHESTMODSEQ as separate rows).

**Search Index — Tantivy:**
- Indexes Subject, Sender, Body (stripped HTML). Per-silo index directories.
- **Single code path, no modes:**
  1. Every message is `add_document()`'d immediately when it hits SQLite (microseconds, in-memory).
  2. Background task calls `commit()` on a fixed 500ms interval (flushes pending documents to disk).
  3. `IndexReader` with `ReloadPolicy::OnCommit` picks up new documents after each commit.
- **Flush-on-query guarantee:** When a search query is submitted, the query path sends a flush signal to the indexer thread (which owns the `IndexWriter` — only the writer can call `commit()`). If uncommitted documents exist, the indexer commits (10-50ms) and signals completion. If no pending docs, skip (0ms). Humans always see complete results. Agents can pass `skip_flush: true` for speed when they don't need the guarantee.
- **Message list is SQLite, not Tantivy.** Browsing folders, smart filters, and structured queries (from, date, flags) hit SQLite directly — always instant. Tantivy is only for full-text body search.
- 50MB heap budget per silo index. Sub-10ms queries across 100k+ messages.

**Crash Consistency — Write-Ahead Intent Log:**
- A dedicated `intents` table in each silo DB records the intended operation (write .eml, move file, update metadata) *before* any mutation begins.
- On daemon startup: replay incomplete intents, scan for orphaned `.eml` files in `new/` with no DB row, verify DB path references resolve.
- `ferro fsck` CLI command for manual reconciliation.

**Maildir Path Sanitization:**
- Folder names from servers are sanitized at the storage boundary: reject `..`, `/`, null bytes. Non-alphanumeric characters replaced. Maximum path component length enforced.
- Mapping `(server_folder_name → sanitized_disk_name)` stored in SQLite.
- All file opens within Maildir use `O_NOFOLLOW` to prevent symlink attacks. Resolved paths validated to be strictly under the account's Maildir root.

### Tier 3: The Daemon (`ferro-daemon`, `ferro-mcp`, `ferro-agent`)

The long-running service. The GUI, CLI, and agents all connect to this — never directly to mail servers.

**Command Dispatcher:** Receives commands from any frontend (`MarkRead(id)`, `Move(id, folder)`, `DraftReply(id, body)`). Updates SQLite, moves Maildir files, queues the action for the sync engine to push to the server.

**Event Bus:** When `ferro-sync` commits a delta:
```
sync → store → event_bus → [GUI, triage_agent, user_agent_1, ...]
```
Each subscriber gets the event, acts on it (or ignores it), and results (labels, drafts, moves) are batched and applied.

**MCP Server:** Exposes the engine as typed tools for AI agents. Any MCP client — Claude, a Python script, a custom agent — connects and gets:

Read tools:
- `ferro_search(query, silo, limit, offset)` — full-text + structured queries with pagination
- `ferro_get_message(id)` — full body, headers, attachments (respects field-level permissions)
- `ferro_get_thread(thread_id)` — full conversation tree with ordering
- `ferro_list_folders(account)` — silo-filtered, includes unread/total counts
- `ferro_list_attachments(msg_id)` — filename, mime_type, size per part
- `ferro_get_attachment(msg_id, part_id)` — raw attachment bytes
- `ferro_get_sender_history(email_addr, silo)` — frequency, past interactions
- `ferro_stream_events(silo, event_types[], filter)` — event subscription with topic filtering

Write tools:
- `ferro_move(id, folder)` — requires `can_move`
- `ferro_label(id, labels[])` — requires `can_label`
- `ferro_archive(id)` — requires `can_move`
- `ferro_draft_reply(id, body, cc)` — requires `can_draft`
- `ferro_compose(to, subject, body, attachments)` — requires `can_draft`
- `ferro_send(draft_id)` — requires `can_send`, goes through approval queue by default
- `ferro_delete(id)` — requires `can_delete`
- `ferro_batch(ops[])` — atomic batch of any write operations, validated as a unit

Coordination tools:
- `ferro_claim(msg_id, agent_id, ttl)` — acquire a lease on a message. Other agents see the claim and skip. Prevents duplicate processing in multi-agent setups. Returns a lease token; expires after TTL if not released.
- `ferro_release(msg_id, lease_token)` — release a claim early
- `ferro_set_annotation(msg_id, key, value)` — structured metadata for agent-to-agent coordination
- `ferro_get_annotations(msg_id)` — read annotations set by any agent

Meta tools:
- `ferro_who_am_i()` — which accounts/silos the agent can access, permission summary
- `ferro_request_escalation(id, reason)` — agent punts to human, receives response via event
- `ferro_get_audit_log(agent_id, since)` — action history for review/undo
- `ferro_undo(action_id)` — revert a previous action (move, label, archive)

**Agent Permissions (fine-grained model, coarse presets):**
```rust
struct AgentPermission {
    agent_id: String,
    preset: Option<Preset>,     // readonly | writer | full — covers 90% of agents
    silos: Vec<Silo>,           // which silo DBs the daemon will open for this agent
    read_scope: ReadScope,      // HeadersOnly | BodyNoAttachments | Full
    can_move: bool,
    can_label: bool,
    can_draft: bool,
    can_send: bool,             // sends go through approval queue
    auto_send: bool,            // bypass approval queue (explicit opt-in)
    can_delete: bool,
    rate_limit_read: Option<u32>,   // reads per minute
    rate_limit_write: Option<u32>,  // writes per minute
    rate_limit_send: Option<u32>,   // sends per minute
    session_ttl: Option<Duration>,  // session expiry, re-auth required
}

enum Preset { Readonly, Writer, Full }
enum ReadScope { HeadersOnly, BodyNoAttachments, Full }
```

Presets in `agents.toml`:
```toml
[[agents]]
id = "triage-v1"
preset = "readonly"     # headers-only, all granted silos, no writes
silos = ["business", "personal"]

[[agents]]
id = "auto-responder"
preset = "writer"       # full read, can draft/move/label, sends go to approval
silos = ["business"]
auto_send = false

[[agents]]
id = "admin-script"
preset = "full"         # everything, explicit opt-in
silos = ["business", "personal"]
auto_send = true
```

**Approval Queue:**
- Pending actions have configurable TTL (default 72h, auto-reject on expiry).
- Batch approval — approve/reject multiple pending actions at once.
- Edit-before-send — user can modify a draft before approving.
- Priority ordering — time-sensitive replies surface first.
- Bidirectional — human can respond back to agent with instructions via escalation events.

**Event Bus:**
- Defined event types: `NewMail`, `MailDeleted`, `MailMoved`, `FlagChanged`, `LabelChanged`, `DraftCreated`, `SendApproved`, `SendRejected`, `EscalationResponse`, `SyncError`, `AgentActionCompleted`.
- Topic-based filtering on subscription (`ferro_stream_events(silo, [NewMail, LabelChanged], filter)`).
- At-least-once delivery with per-agent cursor (like Kafka consumer offsets). Agents that reconnect after downtime replay missed events from their last cursor position.
- Backpressure: if an agent falls too far behind (configurable threshold), events are dropped and the agent receives a `CursorReset` event to trigger a full re-scan.

**AI Inference — InferenceProvider trait:**
```rust
trait InferenceProvider: Send + Sync {
    async fn classify(&self, text: &str, labels: &[&str]) -> Result<Vec<(String, f32)>>;
    async fn summarize(&self, text: &str, max_tokens: u32) -> Result<String>;
    async fn embed(&self, text: &str) -> Result<Vec<f32>>;
}
```
Not embedded in the binary. Sidecar model: local llama.cpp process, Ollama, Claude API, vLLM — whatever the user configures. Built-in agents use this trait; external agents bring their own inference.

### Tier 4: The Presentation Layer (`ferro-web`, `ferro-tauri`)

One Svelte codebase. Two distribution forms. Both connect to the same daemon over the same HTTP/WS API.

**`ferro-web` (Svelte frontend):**
- SvelteKit project, static export. shadcn-svelte components, Tailwind for styling. Bun as the JS toolchain.
- Compiles to static HTML/CSS/JS in `dist/`. The daemon includes the assets via `include_dir!` and serves them at `/`.
- Three-pane layout: sidebar (account tree, folder list with unread counts), virtualized message list (10k+ rows), reading pane.
- Message list fed by SQLite queries via the daemon's HTTP API. Search bar queries Tantivy via the same API.
- Schema sharing: Rust types in `ferro-core` exported to TypeScript via `ts-rs` or `specta`. One source of truth, validated at compile time on both sides.
- Real-time updates via WebSocket subscription to the daemon's event bus.
- Keyboard-driven (`j`/`k`, `/`, `a`, `r`) for power users; fully clickable for everyone else.

**`ferro-tauri` (native shell):**
- Tauri 2.x project that wraps the same `ferro-web` build output.
- Native window, native menu bar, system tray with quick actions (open, sync, quit), native notifications via Tauri Notification plugin.
- Single-instance enforced via `tauri-plugin-single-instance`. Re-launching focuses the existing window instead of spawning a duplicate.
- Cross-platform: `tauri-bundler` produces `.dmg` (macOS), `.msi`/`.exe` (Windows), and Linux packages (`.deb`, `.rpm`, AppImage) from one codebase.
- Built-in auto-updater via Tauri Updater plugin (free signing keys for v1; paid code-signing certs deferred to the horizon).

**Daemon sidecar lifecycle (Tauri mode):**
- On app start: Tauri checks whether a daemon is already responding on the configured port (default `127.0.0.1:7878`). Three cases:
  1. **No daemon running:** Tauri spawns its own `ferro-daemon` child process via `tauri-plugin-shell` on the configured port.
  2. **Daemon running and auth token matches:** Tauri connects to the existing daemon. This is the "user has a headless systemd daemon AND launches the GUI" case — they share state cleanly.
  3. **Daemon running but auth token mismatches** (different user, different installation): Tauri spawns its own daemon on an ephemeral port and connects there. The two daemons coexist, each owning their own data directory.
- On app quit: Tauri sends `SIGTERM` to its spawned daemon (if it spawned one), waits up to 5 seconds for graceful shutdown, then sends `SIGKILL`. If Tauri connected to a pre-existing daemon, it does *not* shut that daemon down on quit.
- On daemon crash: the Svelte frontend detects WebSocket disconnect, displays a "Daemon disconnected, reconnecting..." status, and attempts reconnect with exponential backoff. The Tauri shell additionally attempts to respawn its sidecar daemon (with a maximum of 3 restart attempts in a 60-second window before surfacing a fatal error to the user).
- On port conflict at spawn time: if the configured port is in use by something other than a Ferro daemon, Tauri retries with the next available port and updates its connection target.

**Two distribution forms from one codebase:**
1. **Tauri-bundled native app** — installer per platform. Native window, dock icon, system tray. Best for non-technical users and the daily-driver experience.
2. **Headless daemon binary** — same daemon, serves the same Svelte assets at `localhost:7878`. Best for headless servers (NUC, VPS, Docker), remote access via Tailscale/Wireguard, and PWA mobile clients.

Both forms share the Rust daemon code and the Svelte frontend code. Tauri is a thin packaging layer.

**Daemon ↔ frontend protocol:**
- Transport: HTTP for commands, WebSocket for events. Same surface MCP-over-SSE consumes for remote agents.
- Protocol: JSON, with schemas defined by Rust types and shared with TypeScript via `ts-rs`/`specta`. One source of truth, no drift.
- Auth: **httpOnly session cookie**, set by the daemon on `POST /auth` after the request body matches the bearer token stored at `~/.local/share/ferro/token` (file mode `0600`, platform-equivalent paths on macOS/Windows). Cookie attributes: `HttpOnly`, `SameSite=Strict`, `Path=/`, `Max-Age=2592000`, `Secure` when `X-Forwarded-Proto: https`. The frontend JavaScript never reads or writes the cookie — it's invisible to the page by design. CSRF mitigated by `SameSite=Strict` plus an `Origin` header check on every state-changing request. Single-user — there is one user, the token-becoming-cookie *is* the credential. No login screen.
- First-run flow: daemon detects no token file → generates one → writes it → opens default browser to `http://127.0.0.1:7878/setup?token=...` (token in URL fragment, never logged by servers, consumed once). The setup endpoint validates the fragment, sets the cookie, and redirects to `/`.
- Bind: configurable. Default `127.0.0.1:7878`. Remote access requires explicit user opt-in (changes to `0.0.0.0`, recommended reverse proxy with TLS).
- The daemon doesn't know whether a request comes from the Tauri-shell webview, a regular browser, a CLI invocation, or a future PWA mobile client. The HTTP/WS API is the boundary. The CLI authenticates by reading the token file directly and `POST`ing it to `/auth` to obtain a session cookie that it stores in `~/.config/ferro/session.cookie` (also `0600`).

**HTML email rendering (sandboxed iframe):**
- Email rendered inside `<iframe sandbox="">` within the Svelte app.
- The iframe has an empty sandbox attribute (maximum restriction), strict CSP, JavaScript disabled, navigation blocked, and content sanitized in Rust before injection.
- Tracking pixels blocked by default (remote images require explicit user opt-in per message).
- Layered against the Svelte parent webview, which itself runs Ferro-controlled JS only — never untrusted email content directly.

```
┌─────────────────────────────────────────────────┐
│  Tauri Shell (or browser tab)                   │
│  ┌─────────┬──────────────┬───────────────┐     │
│  │ Sidebar │ Message List │ Reading Pane  │     │
│  │ (Svelte)│ (Svelte)     │ (Svelte +     │     │
│  │         │              │  iframe email)│     │
│  └─────────┴──────────────┴───────────────┘     │
└─────────────────────────────────────────────────┘
         Platform webview (Tauri) or user browser
              │
              ├── Parent context: Svelte app, Ferro-controlled JS
              │
              └── iframe: untrusted email content
                  ├── sandbox=""
                  ├── CSP: default-src 'none'
                  ├── JS disabled
                  └── Sanitized HTML
```

**Defense-in-depth sandbox stack (5 layers always Ferro-enforced, plus 2 layers from the runtime — see §9 for the per-distribution-form breakdown):**
1. **Process isolation** — WebKit/WebView2/WKWebView multi-process. **Tauri mode:** Ferro controls the webview, layer is enforced. **Headless browser mode:** the user's browser provides it; Ferro relies on the user's browser configuration.
2. **Platform webview sandbox** — `webkit_web_context_set_sandbox_enabled(true)` or equivalent. Same caveat as layer 1.
3. **JavaScript disabled in the email iframe** — parent webview runs Svelte JS, but the email iframe does not. Always enforced.
4. **iframe `sandbox=""`** — maximum restriction (empty attribute = all features blocked). Always enforced.
5. **CSP** — `default-src 'none'; img-src data:; style-src 'unsafe-inline'; font-src 'none'` delivered via response header or `<meta>` tag in the iframe document. Always enforced.
6. **Navigation blocked** — iframe sandbox removes top-level and subframe navigation; Tauri additionally rejects navigation in the parent webview via `tauri.conf.json` allowlist. Always enforced.
7. **HTML sanitization** — strip `<meta http-equiv>`, `<script>`, `<link>`, remote URLs in Rust before injection into the iframe. Always enforced.

**The honest read:** in Tauri-bundled mode, all 7 layers are under Ferro's control. In browser-served mode, layers 1-2 are still present but provided by the user's browser, so they're outside Ferro's enforcement. Practically, modern browsers provide robust process isolation by default — browser-served mode is acceptable for technical users who run their own daemon, but Tauri-bundled mode is the strongest configuration and is what non-technical users will get via the installer.

### Tier 5: The CLI & Pipes (`ferro-pipe`) — First Agent Surface

The CLI is not a secondary frontend. **It is the first transport agents use to reach Ferro**, because every shell-spawning agent (Claude Code, Aider, custom scripts, cron jobs) can use it with zero per-agent configuration. Install `ferro` in PATH, the agent can search, read, label, draft, and send.

- `ferro query "from:boss unread" | jq '.[] | .subject'`
- `ferro read MSG_ID | python3 parse_invoice.py`
- `ferro events --since=1h --type=NewMail` (subscribe to event bus)
- `echo "reply body" | ferro reply MSG_ID`
- `ferro draft compose --to alice@example.com --subject "..." --body-file body.md`
- User selects email in the web UI → `Ctrl+|` → inputs `python3 script.py` → daemon forks process, pipes raw MIME to stdin, reads stdout, updates UI.

The CLI talks to the daemon over the same HTTP API the web frontend uses (or directly to the engine library if no daemon is running, for single-shot scripts). MCP arrives in Phase 6 for streaming events and typed schemas; until then, CLI is enough for most agent use cases.

### Tier 6: Automation Rules (`ferro-auto`)

Lightweight trigger system for users who want automated processing without writing a full MCP agent. Three tiers of classification complexity:

| Tier | Mechanism | Complexity | Use case |
|:---|:---|:---|:---|
| **Simple rules** | `automations.toml` static rules | Zero code | "Label all GitHub emails" |
| **Custom scripts** | `automations.toml` pipe action | A script | "Run my Python classifier on new mail" |
| **Full agents** | MCP via `ferro-sdk` | ~10 lines | "Multi-step LLM triage with context" |

```toml
# automations.toml

# Static rule — zero code
[[rules]]
trigger = "NewMail"
silo = "business"
filter = "from:*@github.com"
action = "label"
labels = ["github-notifications"]

# Pipe to custom classifier — any language, any model
[[rules]]
trigger = "NewMail"
silo = "business"
action = "pipe"
command = "python3 ~/scripts/classify.py"
# stdin:  JSON {id, from, subject, body_preview, headers}
# stdout: JSON {labels: [...], annotations: {key: value}, move_to: "folder"}

# Pipe to local ML model
[[rules]]
trigger = "NewMail"
silo = "personal"
action = "pipe"
command = "~/bin/my-rust-classifier"
# same stdin/stdout contract — language-agnostic
```

Rules execute in order. First matching rule wins (unless `continue = true`). Pipe commands receive message data as JSON on stdin, return actions as JSON on stdout. The daemon executes the actions with the same permission model as agents — pipe commands run as a configured agent identity with silo-scoped access.

## 5. Data Flow

```
Internet → JMAP/IMAP → Account Actors → [Maildir + SQLite/silo + Tantivy queue]
                                                ↓
                                           Event Bus (cursor-based, at-least-once)
                                                ↓
                                ┌───────────────┼────────────────┐
                                ↓               ↓                ↓
                         Web (Svelte)      MCP agents          CLI
                         via HTTP/WS       via stdio/SSE       via daemon API
                         (browser or
                          Tauri shell)
```

Inbound: Network → protocol adapter (JMAP JSON / IMAP via Zig framing) → account actor processes deltas → intent logged → .eml written to Maildir → MIME parsed (Rust) → metadata indexed in silo SQLite → message ID enqueued for Tantivy → event pushed to all subscribers via the event bus.

Outbound: Any frontend (web, CLI, MCP agent) sends command → daemon validates auth token (frontend) or agent permissions + silo access (agent) → intent logged → silo SQLite updated → Maildir file moved → intent completed → action queued for sync engine → pushed to server.

## 6. Configuration

Plain text. Version-controllable via Git.

```
~/.config/ferro/
├── config.toml        # accounts, general settings
├── keys.toml          # keybindings
├── agents.toml        # agent registrations + permissions
├── silos.toml         # silo definitions + rules
└── automations.toml   # trigger rules, pipe commands, static filters
```

```toml
# config.toml
[general]
data_dir = "~/Mail"
db_path = "~/.local/share/ferro/ferro.db"
index_path = "~/.local/share/ferro/index"

[[accounts]]
name = "Work"
email = "enrique@tiendakit.com"
provider = "imap"
imap_host = "imap.mail.us-west-2.awsapps.com"
silo = "business"

[[accounts]]
name = "Personal"
email = "enrique@gmail.com"
provider = "imap"
imap_host = "imap.gmail.com"
silo = "personal"
```

```toml
# agents.toml
[[agents]]
id = "triage-v1"
preset = "readonly"
silos = ["business", "personal"]

[[agents]]
id = "auto-responder"
preset = "writer"
mcp_endpoint = "stdio"
silos = ["business"]
auto_send = false
rate_limit_send = 5
session_ttl = "24h"
```

## 7. Crate Map

```
crates/
├── ferro-core        # Domain types, MailProvider trait, Silo, permissions, config, InferenceProvider trait
├── ferro-jmap        # JMAP client (reqwest), Phase 5 implementation
├── ferro-imap        # Custom IMAP client (Tokio + rustls), Phase 1 implementation
├── ferro-parser      # Pure Rust MIME parser (winnow, zero-copy headers, native MimeTree)
├── ferro-store       # Maildir++ blob store + SQLite/WAL metadata + Tantivy search
├── ferro-sync        # Actor-per-account sync engine, conflict resolution
├── ferro-smtp        # SMTP client, DKIM signing, send queue, bounce handling
├── ferro-authn       # Inbound DKIM/SPF/DMARC verification
├── ferro-extract     # Structured content extraction (text/calendar → CalendarEvent, DSN → DeliveryStatus)
├── ferro-crypto      # OpenPGP + Autocrypt (rPGP), message signing/verification
├── ferro-mcp         # MCP server, tool definitions, session management
├── ferro-agent       # Agent runtime, event bus, approval queue, built-in agents, audit log
├── ferro-pipe        # CLI binary, scriptable email streams, first agent surface
├── ferro-auto        # Automation rules engine, pipe execution, trigger system
├── ferro-daemon      # Long-running service, HTTP/WS + MCP transports, orchestrates everything
├── ferro-web         # SvelteKit frontend (static export), shadcn-svelte + Tailwind, built with Bun
├── ferro-tauri       # Tauri 2.x native shell, wraps ferro-web build, daemon as sidecar
├── ferro-sdk         # High-level agent SDK (Rust + Python bindings), scaffold CLI

zig/imap-framing/     # IMAP wire framing optimization layer (static C lib, Phase 5)
```

Note: `ferro-web` may be laid out as a Cargo crate containing a `frontend/` subdirectory with the SvelteKit project, or as a standalone `frontend/` directory at the workspace root with a thin Rust crate that bundles its build output via `include_dir!`. **This decision is part of Phase 0.3 (workspace skeleton) exit criteria** — it must be locked before Phase 1 starts, because changing the layout mid-implementation has high refactor cost.

## 8. Roadmap

See [ROADMAP.md](ROADMAP.md) for the detailed multi-phase plan from prototype to production.

## 8b. Design Decisions Log

Decisions made during architecture review that aren't obvious from the spec:

- **Thread summaries are NOT a protocol primitive.** They're a well-known annotation key (`ferro:summary`) written by the built-in triage agent via `ferro_set_annotation`. If no InferenceProvider is configured, the annotation is absent. Frontends handle this gracefully. Users can replace the summarizer with their own agent.
- **`ferro-extract` only handles standard MIME types with RFCs** (text/calendar, multipart/report). Heuristic extraction (receipts, OTPs, boarding passes) is agent territory — not baked into the engine.
- **`ferro-engine` works headless.** Single-shot scripts and embedded use cases don't need the daemon. The daemon adds multi-client coordination, not core functionality.
- **Binary target: <30MB daemon.** Tantivy + rustls + the rest realistically land at 15-25MB with LTO. The Tauri shell adds ~10-20MB on top in native-app distribution. Both still well under Electron's 100-200MB baseline.
- **Tauri replaces Slint+wry as the native frontend.** Slint + embedded wry was the original choice, justified by "no Electron, GPU-accelerated, native chrome." Tauri delivers the same native chrome with a meaningfully smaller implementation risk (Phase 0's biggest unknown was Slint+wry embedding across Wayland/X11/Windows), and crucially, **Tauri lets the same Svelte codebase ship in two distribution forms**: as a native app and as a daemon-served browser frontend. Slint+wry could not. The losses are at the chrome layer (less direct ownership of the rendering pipeline; less distinctive Rust-everywhere identity) and were judged acceptable since the chrome was never on the "own the critical path" axiom 4 list.
- **Cap'n Proto IPC removed.** Original architecture had Cap'n Proto over Unix socket as the daemon ↔ Slint UI transport. With Slint+wry replaced by Tauri+web, the same HTTP/WS API serves the browser, the Tauri webview, and any future remote client. One transport, multiple consumers.
- **HTTP/WS chosen over gRPC and JSON-RPC for the daemon transport.** gRPC is overkill for local IPC and pulls HTTP/2 baggage. JSON-RPC has no streaming story. HTTP for commands + WebSocket for events is what every modern web frontend already speaks, and is what a future remote-access deployment will use unchanged.
- **The HTTP/WS transport gives up `SO_PEERCRED`.** The original Cap'n Proto over Unix socket allowed the daemon to verify caller UID via kernel-backed peer credentials — a property HTTP over loopback cannot provide. The mitigation is the layered combination of (a) loopback-only bind by default, (b) bearer-token auth on every request, (c) OS-level process isolation between users on the same machine, and (d) file-mode-`0600` token storage that only the daemon's user can read. For single-user self-hosted deployment this is acceptable; for multi-user deployment it would not be (which is one reason multi-user is not on the roadmap). The honest cost of switching transports is the loss of one defense layer — the kernel — replaced by application-level token verification.
- **CLI is the first agent transport.** Earlier framing positioned MCP as the primary agent surface. The reality is that every shell-spawning agent (Claude Code, Aider, scripts) can use a CLI today with zero configuration, while MCP requires per-client setup. CLI ships in Phase 1 alongside the engine; MCP arrives in Phase 6 when streaming events and typed schemas matter.
- **Single-user, no login screen.** A bearer token at file mode `0600` is the credential. Multi-user is not on the roadmap and not in the architecture — adding it later would mean per-user namespacing on top of silos, which is a different product.

## 9. Security Model

End-to-end, every layer:

**Network:**
- TLS required by default (`require_tls = true`). Refuse to authenticate over plaintext unless user explicitly opts out per-account.
- STARTTLS downgrade protection: reject connections that fail to upgrade.
- Credentials stored in OS keyring (`libsecret` on Linux, Credential Manager on Windows). Never in plaintext TOML. `config.toml` references accounts; secrets live in the keyring.
- Optional `pin_cert_fingerprint` per account for TOFU certificate pinning.

**Parser:**
- Max MIME nesting depth: 64 levels. Max header line: 998 chars. Max header block: 1MB. Max body part: 50MB.
- Filename sanitization on `Content-Disposition`: reject `..`, `/`, null bytes.
- Charset allow-list. Fuzz-tested with 10GB+ adversarial corpus.

**Storage:**
- Per-silo databases — physical file separation, not logical views.
- All SQL via parameterized queries (`rusqlite` bindings). No string interpolation. Enforced by lint.
- Maildir path sanitization: folder names slugified, `../` rejected, resolved paths validated under account root.
- `O_NOFOLLOW` on all file opens in Maildir tree (symlink attack prevention).
- Write-ahead intent log for crash consistency.

**Daemon:**
- HTTP/WS server bound to `127.0.0.1:7878` by default (loopback only). Remote bind requires explicit user opt-in via config.
- **Auth (single-user, two-stage):**
  - Stage 1 — bearer token at file mode `0600` in `~/.local/share/ferro/token`. Generated at first run. The token is the long-lived credential; only the daemon's user can read the file.
  - Stage 2 — `POST /auth` with the bearer token in the request body returns a session via `Set-Cookie: ferro_auth=<random-session-id>; HttpOnly; SameSite=Strict; Path=/; Max-Age=2592000`. Subsequent requests carry the cookie automatically (browsers send it; CLI persists it in `~/.config/ferro/session.cookie` mode `0600`).
  - The session cookie is `HttpOnly` so frontend JavaScript cannot read it — immune to XSS exfiltration via a malicious dependency.
  - CSRF mitigated by `SameSite=Strict` (browser refuses to send the cookie on cross-origin requests) plus an `Origin` header check on every state-changing endpoint (the daemon rejects requests where `Origin` doesn't match the configured bind).
  - Token rotation via `ferro reset-token`: generate new token → write to file → invalidate old token after a 5-minute grace window → existing CLI sessions and browser cookies fail their next request → CLI re-reads file and re-authenticates → browser redirects to `/setup` to consume a new fragment token.
- For remote-bind deployments, users are expected to terminate TLS at a reverse proxy (Caddy, nginx, Traefik). The daemon does not bake in TLS — that's a deployment concern. The cookie's `Secure` flag is set when the daemon sees `X-Forwarded-Proto: https`.
- MCP transport: stdio for local agents (`fork(2)` + pipes, no network, no auth needed beyond the parent's process boundary), SSE for remote agents (cookie or `Authorization` header, same auth stack as HTTP).
- Per-agent session tokens with configurable TTL for MCP. Revocation via `ferro_revoke_agent`.

**Threat model for the cookie auth:**
- *XSS via malicious frontend dep:* mitigated. The cookie is `HttpOnly`, so a compromised dep cannot exfiltrate it. The dep can still issue requests on the user's behalf as long as it stays within the user's browser tab — but cannot send the cookie elsewhere. This is a meaningful improvement over `localStorage` where the dep could read the token and POST it to an attacker.
- *CSRF from a malicious site the user visits:* mitigated by `SameSite=Strict` (the cookie is not sent on cross-origin requests) plus the `Origin` header check (the daemon refuses requests claiming to come from elsewhere).
- *Network sniffing on loopback:* not a concern — loopback traffic is not visible to other users on the machine, and remote-bind requires the user to terminate TLS.
- *Stolen token file:* an attacker who can read `~/.local/share/ferro/token` is already root or the daemon's user — at which point all bets are off. File mode `0600` is the floor.
- *Stolen session cookie:* an attacker with shell access who can read `~/.config/ferro/session.cookie` can impersonate the CLI until the next token rotation. Same threat as the token file. `ferro reset-token` revokes both.
- *Lost/forgotten token:* the user can `ferro reset-token` (writes a new token, opens the browser to consume it) or delete the token file (next daemon restart generates a fresh one).

**Agent:**
- Silo-scoped: daemon never opens a silo database the agent doesn't have permission for.
- Field-level read scoping: `HeadersOnly`, `BodyNoAttachments`, `Full`.
- Per-operation-class rate limits (read/write/send).
- Draft creation gated by `can_draft` (prevents data exfiltration via draft encoding).
- `ferro_list_folders` filtered by granted silos (prevents cross-silo structure inference).
- Audit log per agent. All actions recorded, reversible via `ferro_undo`.

**Rendering sandbox — 5 layers Ferro always enforces, plus 2 layers from the runtime:**

The Svelte frontend renders untrusted HTML email inside a sandboxed iframe. The full defense-in-depth stack has seven elements, but **only five are under Ferro's direct control in all distribution forms**. The other two come from the runtime hosting the webview — they exist in both Tauri-bundled and browser-served modes, but in browser-served mode they depend on the user's browser configuration, not Ferro's.

**Layers Ferro always enforces (regardless of distribution form):**
1. **JavaScript disabled in the email iframe** — the iframe's `sandbox=""` attribute blocks all scripts. The parent webview runs Ferro-controlled Svelte JS, never untrusted email content.
2. **iframe `sandbox=""`** — empty attribute = all features blocked: scripts, forms, top-navigation, popups, modals, pointer-lock, presentation, downloads.
3. **CSP** — `default-src 'none'; img-src data:; style-src 'unsafe-inline'; font-src 'none'` delivered via response header or `<meta>` in the iframe document.
4. **Navigation blocked** — iframe sandbox removes top-level and subframe navigation. In Tauri-bundled mode, the parent webview's navigation is additionally constrained via `tauri.conf.json` allowlist.
5. **HTML sanitization in Rust** — strip `<meta http-equiv>`, `<script>`, `<link>`, remote URLs before injection into the iframe. Done by `ferro-parser` / `ferro-store` before HTML leaves the daemon.

**Layers provided by the runtime (Ferro-controlled in Tauri mode, user-browser-controlled in browser-served mode):**
6. **Platform webview sandbox** — `webkit_web_context_set_sandbox_enabled` (WebKitGTK), WKWebView's built-in sandbox (macOS), WebView2 sandbox (Windows). In **Tauri-bundled mode**, Ferro configures and enforces this. In **browser-served mode**, the user's browser provides it but Ferro cannot guarantee its configuration.
7. **Process isolation** — WebKit/WKWebView/WebView2 each render web content in a separate sandboxed process. In **Tauri-bundled mode**, this isolation is the platform webview Ferro controls. In **browser-served mode**, this isolation is provided by whatever browser the user runs (Firefox, Chrome, etc.) — Ferro relies on the user's browser security.

**Practical summary:** Tauri-bundled mode enforces all 7 layers under Ferro's control. Browser-served mode enforces 5 layers under Ferro's control and 2 layers via the user's browser. Modern browsers provide robust process isolation by default, so browser-served mode is acceptable for technical users — but the Tauri-bundled native app is the strongest configuration and is what the installer ships to non-technical users.

Tracking pixels blocked by default (remote images require explicit per-message user opt-in).

**Crypto:**
- Private keys stored in GPG agent or OS keyring. Never on disk unencrypted. Never exposed via MCP tools.
- Autocrypt: convenience mode auto-imports keys from headers. `strict` mode available per-silo requiring manual key verification.
- Key-change warnings surfaced in UI and as events to agents.
- Decrypted message bodies marked as such; subject to silo access controls.

## 10. Key Constraints

- <30MB daemon binary, <50MB RAM idle
- Tauri shell adds ~10-20MB on top in native-app distribution
- Sub-10ms full-text queries across 100k+ messages
- Zero cross-contamination between silos — enforced by physical database separation
- Cross-platform Linux + macOS + Windows from day one (CI builds all three)
- All config is plain text, version-controllable
- Credentials never in plaintext files
- Single-binary distribution: frontend assets bundled into the daemon via `include_dir!`
- Single-user: bearer token at file mode `0600`, no login screen, multi-user not in scope
