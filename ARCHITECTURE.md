# Ferro — Architecture Specification v2.0

> The inbox is a database. The daemon is the server. The protocol is the moat.

See [PHILOSOPHY.md](PHILOSOPHY.md) for the axioms and tenets that drive every decision here.

## 1. System Overview

Ferro treats email not as a transient network view, but as a **local, queryable, scriptable, agent-accessible database**. It solves the "GUI Wall" via a split rendering architecture, the "Sync Wall" via an actor-based state machine with JMAP-native semantics, and the "Agent Wall" by exposing the entire engine as an MCP server.

**Core Properties:**
- **Data Portability:** Raw .eml files on disk (Maildir++). If the DB corrupts, emails survive. Accessible by mutt, grep, any Unix tool.
- **Zero Bloat:** <30MB binary, <50MB RAM idle. No Chromium/Electron.
- **Strict Bucketing:** Multi-account silo isolation enforced by physically separate database files per silo.
- **Scriptable:** Every email is a stdin/stdout pipe target.
- **Agent-Native:** MCP server gives any AI agent typed, permissioned, silo-scoped access to the full mailbox.
- **Local-First:** No data leaves the machine unless explicitly syncing or through user-granted agent API calls.
- **JMAP-First:** JMAP is both the mental model and the first implementation target. IMAP comes second as a compatibility layer.

## 2. System Architecture

Ferro is three things:
1. **Engine** — An embeddable Rust library. SQLite for email. Works headless with no daemon — agent frameworks, single-shot scripts, and embedded use cases can `use ferro_engine` directly. The engine is the product; everything else is built on it.
2. **Daemon** — An optional orchestrator that adds multi-client coordination, the event bus, the MCP server, and background sync. Required for concurrent access (GUI + agents), not required for single-process embedded use.
3. **Client** — A native Slint + wry GUI. One frontend among many.

```
┌─────────────────────────────────────────────────────┐
│  FRONTENDS (all equal citizens)                     │
│  Slint+wry GUI │ CLI/pipes │ MCP agents │ TUI       │
├─────────────────────────────────────────────────────┤
│  ferro-daemon (long-running service)                │
│  MCP server + event bus + approval queue            │
├─────────────────────────────────────────────────────┤
│  ferro-engine (embeddable library)                  │
│  sync actors │ store │ search │ parser │ crypto     │
├─────────────────────────────────────────────────────┤
│  DISK (per-silo databases)                          │
│  Maildir++ (.eml blobs) │ SQLite/silo │ Tantivy    │
└─────────────────────────────────────────────────────┘
```

## 3. Technology Stack

| Component | Technology | Rationale |
|:---|:---|:---|
| **MIME Parsing** | **Rust** (`winnow` combinators) | Zero-copy header slicing, native MIME tree, no FFI boundary. Allocates only for Base64/QP/charset. |
| **IMAP Wire Framing** | **Zig** (static lib, C-ABI) | Streaming byte-level parsing of partial TCP reads. Ring buffer management without allocator overhead. Built when IMAP adapter ships (second priority). |
| **Core Logic & Sync** | **Rust** (Tokio async runtime) | Memory safety for state machines. Async I/O for 20+ concurrent IMAP IDLE connections. |
| **Blob Storage** | **Maildir++** (flat files) | Crash resilience. Data portability. greppable. No lock-in. |
| **Relational Metadata** | **SQLite** (WAL mode) | Battle-tested, zero-config, queryable by external scripts. Foreign keys enforce silo isolation. |
| **Full-Text Search** | **Tantivy** (Rust) | Sub-10ms full-text search across 100k+ emails. Beats SQLite FTS5. |
| **Native UI Chrome** | **Slint** (Rust) | GPU-accelerated (Vulkan/Metal). Instant load, native feel, tiny binary. |
| **HTML Renderer** | **wry** (embedded webview) | Embedded inside Slint window. WebKitGTK/WebView2 provide process isolation for free. No Tauri framework overhead. |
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

### Tier 4: The Presentation Layer (`ferro-ui`)

Single window. Single process. Full security.

**The Slint Window (The Shell):**
- Draws window frame, sidebar (account tree), message list (virtualized 10k+ row scrolling), composer, agent approval queue.
- GPU-rendered via Vulkan/Metal.

**Daemon ↔ UI IPC:**
- Transport: Unix socket (Linux), named pipe (Windows).
- Protocol: Cap'n Proto RPC — zero-copy deserialization, schema evolution, bidirectional streaming (for the event bus), mature Rust implementation (`capnp-rpc`). Not gRPC (overkill for local IPC, pulls HTTP/2). Not JSON-RPC (too slow for 100k message lists).
- The GUI is just another client of the daemon, same as agents and CLI. No special privileges beyond implicit trust (verified via `SO_PEERCRED`).

**Embedded wry Webview (The Reading Pane):**
- `wry` (Tauri's underlying webview crate) embedded directly inside the Slint window via `RawWindowHandle` / `build_as_child()`. On Linux/Wayland, embedded via GTK container using `WebViewBuilderExtUnix::build_gtk()`.
- No separate window. No overlay. No Z-order bugs. One focus domain, one accessibility tree. Works on Wayland, X11, and Windows.
- When user clicks an email, daemon reads the .eml from Maildir, extracts HTML, passes to the embedded webview.

**Process Isolation (built into the platform — free):**
- WebKitGTK (Linux): Web content renders in a separate sandboxed "WebContent process." Network I/O in a separate "NetworkProcess." The app (UIProcess) never executes untrusted code.
- WebView2 (Windows): Chromium's full multi-process model. Separate renderer process per webview.
- A crash or exploit in the web content process does NOT bring down the UI.

```
┌─────────────────────────────────────────────────┐
│  Slint Window (single OS window)                │
│  ┌─────────┬──────────────┬───────────────┐     │
│  │ Sidebar │ Message List  │ Reading Pane  │     │
│  │ (Slint) │ (Slint)      │ (embedded wry)│     │
│  └─────────┴──────────────┴───────────────┘     │
└─────────────────────────────────────────────────┘
         UIProcess (ferro-ui)
              │
              ├── WebContent Process (sandboxed, separate PID)
              │   └── Renders HTML, JS disabled
              │
              └── NetworkProcess (separate PID)
                  └── Blocked by CSP default-src 'none'
```

**Defense-in-depth sandbox stack (7 layers):**
1. **Process isolation** — WebContent in separate sandboxed PID (WebKit/Chromium built-in)
2. **WebKit sandbox** — `webkit_web_context_set_sandbox_enabled(true)`
3. **JavaScript disabled** — `enable-javascript: false` + `enable-javascript-markup: false`
4. **iframe sandbox** — `sandbox=""` (maximum restriction, empty = all blocked)
5. **CSP** — `default-src 'none'; img-src data:; style-src 'unsafe-inline'; font-src 'none'` delivered via custom URI scheme handler
6. **Navigation blocked** — wry `navigation_handler` rejects all navigation attempts
7. **HTML sanitization** — strip `<meta http-equiv>`, `<script>`, `<link>`, remote URLs before injection into webview

Tracking pixels blocked by default (remote images require explicit user opt-in per message).

### Tier 5: The CLI & Pipes (`ferro-pipe`)

- `ferro query "from:boss unread" | jq '.[] | .subject'`
- `ferro read MSG_ID | python3 parse_invoice.py`
- `echo "reply body" | ferro reply MSG_ID`
- User selects email in GUI → `Ctrl+|` → inputs `python3 script.py` → app forks process, pipes raw MIME to stdin, reads stdout, updates UI.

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
                                          ↙    ↓     ↘
                                       GUI   Agents   CLI
```

Inbound: Network → protocol adapter (JMAP JSON / IMAP via Zig framing) → account actor processes deltas → intent logged → .eml written to Maildir → MIME parsed (Rust) → metadata indexed in silo SQLite → message ID enqueued for Tantivy → event pushed to all subscribers.

Outbound: Any frontend sends command → daemon validates agent permissions + silo access → intent logged → silo SQLite updated → Maildir file moved → intent completed → action queued for sync engine → pushed to server.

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
├── ferro-core        # Domain types, MailProvider trait, Silo, permissions, config
├── ferro-jmap        # JMAP client (reqwest) — first implementation target
├── ferro-imap        # Custom IMAP client (Tokio + rustls) — second priority
├── ferro-parser      # Pure Rust MIME parser (winnow, zero-copy headers, native MimeTree)
├── ferro-store       # Maildir++ blob store + SQLite/WAL metadata + Tantivy search
├── ferro-sync        # Actor-per-account sync engine, conflict resolution
├── ferro-smtp        # SMTP client, DKIM signing, send queue, bounce handling
├── ferro-authn       # Inbound DKIM/SPF/DMARC verification
├── ferro-extract     # Structured content extraction (text/calendar → CalendarEvent, DSN → DeliveryStatus)
├── ferro-crypto      # OpenPGP + Autocrypt (rPGP), message signing/verification
├── ferro-mcp         # MCP server, tool definitions, session management
├── ferro-agent       # Agent runtime, event bus, approval queue, built-in agents
├── ferro-pipe        # CLI interface, unix pipes, scriptable email streams
├── ferro-auto        # Automation rules engine, pipe execution, trigger system
├── ferro-daemon      # Long-running service, orchestrates everything
├── ferro-ui          # Slint native GPU-rendered UI + embedded wry webview, connects to daemon via IPC
├── ferro-sdk         # High-level agent SDK (Rust + Python bindings), scaffold CLI

zig/imap-framing/     # IMAP wire framing only (static C lib, built when IMAP ships)
```

## 8. Roadmap

See [ROADMAP.md](ROADMAP.md) for the detailed multi-phase plan from prototype to production.

## 8b. Design Decisions Log

Decisions made during architecture review that aren't obvious from the spec:

- **Thread summaries are NOT a protocol primitive.** They're a well-known annotation key (`ferro:summary`) written by the built-in triage agent via `ferro_set_annotation`. If no InferenceProvider is configured, the annotation is absent. Frontends handle this gracefully. Users can replace the summarizer with their own agent.
- **`ferro-extract` only handles standard MIME types with RFCs** (text/calendar, multipart/report). Heuristic extraction (receipts, OTPs, boarding passes) is agent territory — not baked into the engine.
- **`ferro-engine` works headless.** Single-shot scripts and embedded use cases don't need the daemon. The daemon adds multi-client coordination, not core functionality.
- **Binary target relaxed to <30MB.** 20MB was aspirational. Tantivy + Slint + wry + rustls realistically land at 20-25MB with LTO. 30MB cap is comfortable. Still 3-7x smaller than Thunderbird.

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
- Unix socket created with mode `0700`. Peer credentials verified via `SO_PEERCRED` on every connection.
- Binds to Unix socket only by default. TCP support (if ever added) requires TLS + authentication + explicit opt-in.
- Session tokens with configurable TTL. Revocation via `ferro_revoke_agent`.

**Agent:**
- Silo-scoped: daemon never opens a silo database the agent doesn't have permission for.
- Field-level read scoping: `HeadersOnly`, `BodyNoAttachments`, `Full`.
- Per-operation-class rate limits (read/write/send).
- Draft creation gated by `can_draft` (prevents data exfiltration via draft encoding).
- `ferro_list_folders` filtered by granted silos (prevents cross-silo structure inference).
- Audit log per agent. All actions recorded, reversible via `ferro_undo`.

**Rendering (7-layer sandbox):**
1. Process isolation (WebKitGTK/WebView2 multi-process, free)
2. WebKit process sandbox (`webkit_web_context_set_sandbox_enabled`)
3. JavaScript disabled (`enable-javascript: false`)
4. iframe `sandbox=""` (maximum restriction)
5. CSP: `default-src 'none'; img-src data:; style-src 'unsafe-inline'; font-src 'none'`
6. Navigation blocked (wry `navigation_handler` rejects all)
7. HTML sanitization: strip `<meta http-equiv>`, `<script>`, `<link>`, remote URLs

**Crypto:**
- Private keys stored in GPG agent or OS keyring. Never on disk unencrypted. Never exposed via MCP tools.
- Autocrypt: convenience mode auto-imports keys from headers. `strict` mode available per-silo requiring manual key verification.
- Key-change warnings surfaced in UI and as events to agents.
- Decrypted message bodies marked as such; subject to silo access controls.

## 10. Key Constraints

- <30MB binary, <50MB RAM idle
- Sub-10ms full-text queries across 100k+ messages
- Zero cross-contamination between silos — enforced by physical database separation
- Cross-platform Linux/Windows
- All config is plain text, version-controllable
- Credentials never in plaintext files
