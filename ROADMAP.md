# Ferro — Roadmap

From prototype to production. Every phase has a clear goal, deliverables, validation criteria, and swarm assignments. No phase is skipped. No feature is deferred to "someday" — everything lives in a phase.

See [PHILOSOPHY.md](PHILOSOPHY.md) for axioms. See [ARCHITECTURE.md](ARCHITECTURE.md) for the full technical spec.

**Priority order:** IMAP users on Wayland are the first audience. A working email client for Gmail, AWS WorkMail, and Spacemail ships before JMAP or agents. The MailProvider trait is still designed with JMAP semantics — IMAP adapts *up* to that abstraction — so nothing is thrown away when JMAP ships later.

---

## Phase 0: Foundation Validation

**Goal:** Prove the two biggest risks before writing a single line of product code.

### 0.1 — Slint + wry prototype
- [ ] Minimal Slint window with three-pane layout (sidebar, message list, reading pane).
- [ ] Embed wry webview in the reading pane area.
- [ ] Render static HTML email content in the webview.
- [ ] Test on Wayland (primary target), X11, and Windows.
- [ ] Validate: focus management, resize behavior, DPI scaling, accessibility (screen reader sees one window tree).
- [ ] **If it works** → proceed to Phase 1.
- [ ] **If it doesn't** → evaluate Iced (webview widget in development) or GTK4-native approach. Resolve before any other work begins.
- [ ] **This is the very first task. Do not build 17 crates on an unproven UI foundation.**

### 0.2 — Nix dev environment
- [ ] `flake.nix` fully working: Rust toolchain, Zig, Slint deps, wry/WebKitGTK deps, SQLite, pkg-config.
- [ ] `direnv allow` drops into a complete build environment.
- [ ] CI pipeline (GitHub Actions) builds from the flake.

### 0.3 — Workspace skeleton
- [ ] All 17 crate `Cargo.toml` files with correct workspace dependencies.
- [ ] Each crate compiles (empty `lib.rs` / `main.rs` stubs).
- [ ] `cargo build` succeeds. `cargo test` succeeds (zero tests, zero failures).

**Exit criteria:** Slint + wry renders HTML on all three platforms. Workspace compiles. CI green.

---

## Phase 1: Core Engine + IMAP

**Goal:** Sync email from Gmail, AWS WorkMail, and Spacemail via IMAP. Store locally, query via CLI.

The MailProvider trait uses JMAP-native semantics (`fetch_deltas`, `push_local_changes`, `watch`, `execute_batch`). The IMAP adapter conforms *up* to this abstraction — when JMAP ships later, the trait is already correct.

All swarms run in parallel — no cross-crate dependencies between them.

### 1.1 — ferro-core
- [ ] `MailProvider` trait (JMAP-first semantics: `fetch_deltas`, `push_local_changes`, `watch`, `execute_batch`).
- [ ] Domain types: `Account`, `AccountId`, `Folder`, `FolderRole`, `Message`, `MessageId`, `Envelope`, `Flags`, `Address`, `Silo`.
- [ ] `AgentPermission` struct with presets.
- [ ] Config parsing (`config.toml`, `silos.toml`).

### 1.2 — ferro-parser
- [ ] Pure Rust MIME parser using `winnow`.
- [ ] `parse(bytes) → MimeTree` — multipart walking, nested `message/rfc822`, attachment metadata.
- [ ] Zero-copy header slicing. Allocation for Base64/QP/charset conversion.
- [ ] Security limits enforced: max nesting (64), max header line (998), max header block (1MB), max body part (50MB), filename sanitization, charset allow-list.
- [ ] Fuzz harness: `cargo-fuzz` target with seed corpus from real-world email. Goal: zero panics on 10GB adversarial input.

### 1.3 — ferro-store
- [ ] **Maildir writer:** Atomic write to `tmp/`, move to `new/` → `cur/`. Path sanitization (slugify folder names, reject traversal). `O_NOFOLLOW`. Mapping table in SQLite.
- [ ] **Per-silo SQLite databases:** `ferro.db` (global config), `{silo}.db` (folders, messages, flags, sync state). WAL mode. FK constraints. Parameterized queries only (linted).
- [ ] **Sync state table:** `(account_id, entity_type, state_token, updated_at)`.
- [ ] **Tantivy integration:** Per-silo index. `add_document()` on insert (µs). Background commit every 500ms. Flush-on-query via signal to writer thread.
- [ ] **Intent log:** `intents` table. Log before mutate. Replay on startup. `ferro fsck` CLI command.
- [ ] Validation: concurrent read/write stress test. Crash recovery test (kill -9 mid-write, restart, verify consistency). Cross-silo leak test (must be physically impossible).

### 1.4 — ferro-imap + ferro-sync
- [ ] **ferro-imap:** Custom IMAP client (Tokio + rustls). `ImapAdapter` implements `MailProvider` — adapts IMAP up to JMAP-semantic trait.
- [ ] IDLE monitoring (one sub-task per folder via `JoinSet`).
- [ ] CONDSTORE / QRESYNC for efficient delta sync.
- [ ] OAuth2 for Gmail (Google's IMAP requires it). Standard auth for AWS WorkMail, Spacemail.
- [ ] **ferro-sync:** `AccountSyncActor` with `SyncStrategy::Imap` and `FolderConnectionPool`. Phased initial sync (envelopes newest-first → bodies → deep index). Conflict resolution (server-authoritative).
- [ ] Validation: connect to real Gmail, AWS WorkMail, and Spacemail accounts → full initial sync → delta sync on new mail → verify Maildir + SQLite + Tantivy all consistent. Mock IMAP server that randomly drops connections, reorders UIDs, sends malformed responses — must pass without panics.

### 1.5 — ferro-daemon + ferro-pipe
- [ ] **ferro-daemon:** Process lifecycle (daemonize, PID file, signal handling). Cap'n Proto RPC server over Unix socket. Socket permissions `0700`. `SO_PEERCRED` verification. Wires together: sync engine + store + event dispatch.
- [ ] **ferro-pipe:** CLI binary. `ferro sync` (trigger sync). `ferro query "from:X unread"` (SQLite + Tantivy). `ferro read MSG_ID` (read from Maildir, parse, output). `ferro folders` (list folders). JSON output for piping to `jq`.
- [ ] Validation: `ferro sync && ferro query "subject:test" | jq` works end-to-end against Gmail.

**Exit criteria:** Full IMAP sync works against Gmail, AWS WorkMail, and Spacemail. Email stored in Maildir + SQLite + Tantivy. CLI can query, read, and pipe email. Daemon runs as a background service.

---

## Phase 2: Full Client

**Goal:** A native Wayland GUI that lets users browse, read, compose, and send email across all three accounts.

### 2.1 — ferro-ui (shell)
- [ ] Slint three-pane layout: sidebar (account tree, folder list with unread counts), message list (virtualized scrolling for 10k+ rows), reading pane.
- [ ] Connects to daemon via Cap'n Proto IPC.
- [ ] Folder navigation, message selection, flag toggling (read/unread, starred).
- [ ] Search bar → queries Tantivy via daemon → results in message list.
- [ ] Keyboard-driven: `j`/`k` navigation, `/` search, `a` archive, `r` reply, `Ctrl+|` pipe.
- [ ] Sync status indicator. Indexing progress bar.

### 2.2 — ferro-ui (webview reading pane)
- [ ] Embedded wry webview with full 7-layer sandbox.
- [ ] Click message → daemon reads .eml → parses HTML → sanitizes → injects into webview.
- [ ] Remote image blocking with per-message "load images" button.
- [ ] Plain text fallback rendering for messages without HTML.

### 2.3 — ferro-ui (composer)
- [ ] Slint-native compose window. To/Cc/Bcc fields with address autocomplete (from sender history in SQLite).
- [ ] Plain text and HTML composition. Markdown → HTML conversion.
- [ ] Attachment picker.
- [ ] Reply/reply-all/forward with proper quoting.
- [ ] Drafts saved to silo SQLite + Maildir.

### 2.4 — ferro-smtp
- [ ] SMTP client (Tokio + rustls). TLS required.
- [ ] DKIM signing per-account (key stored in OS keyring).
- [ ] Persistent send queue in silo SQLite. Exponential backoff on failure.
- [ ] DSN (bounce) parsing → `SendBounced` event on the event bus.
- [ ] Validation: compose email in GUI → send → verify delivery. Simulate server failure → verify retry. Parse bounce → verify event.

**Exit criteria:** Full email client experience on Wayland. Browse folders across Gmail/AWS WorkMail/Spacemail, read HTML email securely, compose, send, receive. Keyboard-driven. Silo isolation keeps accounts separate.

---

## Phase 3: JMAP + Protocol Hardening

**Goal:** Add Fastmail/JMAP support. Optimize IMAP wire framing. Verify sender authenticity.

### 3.1 — ferro-jmap
- [ ] JMAP client over `reqwest`. Session discovery (`.well-known/jmap`). `Email/get`, `Email/changes`, `Email/query`, `Mailbox/get`, `Mailbox/changes`. OAuth2 + bearer token auth. Fastmail as test target.
- [ ] `SyncStrategy::Jmap` in `AccountSyncActor`. Delta sync via state tokens.
- [ ] Validation: connect to real Fastmail account → full initial sync → delta sync on new mail → verify Maildir + SQLite + Tantivy all consistent.

### 3.2 — Zig IMAP wire framing
- [ ] `zig/imap-framing/`: streaming byte-level state machine.
- [ ] TCP read framing, IMAP literal handling (`{N}\r\n<N bytes>`), continuation parsing, response tokenization.
- [ ] Ring buffer management. Incremental parsing across fragmented TCP segments.
- [ ] C-ABI export. Consumed by `ferro-imap` via FFI.
- [ ] Built with `-Doptimize=ReleaseSafe` (bounds checks preserved).
- [ ] Fuzz-tested with adversarial IMAP response corpus.

### 3.3 — ferro-authn
- [ ] DKIM signature verification on every inbound message.
- [ ] SPF record checking (DNS lookups against Received headers).
- [ ] DMARC alignment validation.
- [ ] Results stored per-message: `auth_results: { dkim, spf, dmarc }` each `pass|fail|none`.
- [ ] UI integration: verified badge / warning icon on message header.

**Exit criteria:** Fastmail syncs via JMAP. IMAP wire framing optimized via Zig. DKIM/SPF/DMARC verified on every message.

---

## Phase 4: Agent Protocol

**Goal:** Any MCP client can connect to Ferro and operate on email with typed, permissioned tools.

### 4.1 — ferro-mcp
- [ ] MCP server implementation (using `rmcp` SDK).
- [ ] All read tools: `ferro_search`, `ferro_get_message`, `ferro_get_thread`, `ferro_list_folders`, `ferro_list_attachments`, `ferro_get_attachment`, `ferro_get_sender_history`, `ferro_stream_events`.
- [ ] All write tools: `ferro_move`, `ferro_label`, `ferro_archive`, `ferro_draft_reply`, `ferro_compose`, `ferro_send`, `ferro_delete`, `ferro_batch`.
- [ ] Coordination tools: `ferro_claim`, `ferro_release`, `ferro_set_annotation`, `ferro_get_annotations`.
- [ ] Meta tools: `ferro_who_am_i`, `ferro_request_escalation`, `ferro_get_audit_log`, `ferro_undo`.
- [ ] Transport: stdio (for local agents) + SSE (for remote/web agents).

### 4.2 — ferro-agent
- [ ] **Event bus:** Typed events (`NewMail`, `MailDeleted`, `MailMoved`, `FlagChanged`, `LabelChanged`, `DraftCreated`, `SendApproved`, `SendRejected`, `EscalationResponse`, `SyncError`, `AgentActionCompleted`). Topic filtering. Per-agent cursors (at-least-once delivery). Backpressure with `CursorReset`.
- [ ] **Permission enforcement:** Preset expansion (`readonly`, `writer`, `full`). Silo DB routing. Field-level read scoping (`HeadersOnly`, `BodyNoAttachments`, `Full`). Per-operation-class rate limits. Session TTL.
- [ ] **Approval queue:** Pending action storage. TTL with auto-reject. Batch approve/reject. Edit-before-send. Priority ordering. Bidirectional escalation responses.
- [ ] **Claim/lease:** Distributed message locking with TTL expiry.
- [ ] **Audit log:** Per-agent action history. Supports `ferro_undo`.
- [ ] Validation: two agents connect simultaneously, subscribe to events, claim messages, write annotations, submit drafts for approval. No races, no duplicate processing.

### 4.3 — ferro-sdk
- [ ] **Rust SDK:** High-level wrapper over MCP. `FerroClient::connect()`, `.search()`, `.on_new_mail(callback)`, `.label()`, `.draft_reply()`. Handles auth, cursor management, reconnection.
- [ ] **Python SDK:** `pip install ferro-sdk`. Same high-level API via `pyo3` bindings or MCP stdio bridge.
- [ ] **Scaffold CLI:** `ferro scaffold triage-agent --lang rust` generates a working template project with `Cargo.toml`, event subscription, and example classification logic.
- [ ] Validation: `ferro scaffold triage-agent` → edit 5 lines → agent connects and triages email.

### 4.4 — ferro-auto
- [ ] **Rules engine:** Parse `automations.toml`. Match triggers (`NewMail`, `FlagChanged`, etc.) against filters (`from:*@github.com`, `silo:business`).
- [ ] **Static actions:** `label`, `move`, `archive`, `mark_read`.
- [ ] **Pipe actions:** Fork process, pipe message JSON to stdin, parse JSON response from stdout, execute resulting actions.
- [ ] Rules run as a configured agent identity with silo-scoped permissions.
- [ ] Validation: `automations.toml` with 3 rules → new mail arrives → rules execute correctly in order → labels applied, pipe script runs.

**Exit criteria:** MCP server fully operational. External agent (Claude, Python script) connects and performs full email triage. SDK scaffold produces a working agent in minutes. Automation rules process new mail automatically. Approval queue visible in UI.

---

## Phase 5: Security + Intelligence

**Goal:** E2EE, structured content extraction, inference providers, built-in agents.

### 5.1 — ferro-crypto
- [ ] OpenPGP integration via `rPGP`.
- [ ] Encrypt, decrypt, sign, verify messages.
- [ ] Autocrypt: convenience mode (auto-import keys from headers), strict mode (manual verification per-silo).
- [ ] Key management: private keys in GPG agent or OS keyring. Never on disk unencrypted. Never exposed via MCP.
- [ ] Key-change warnings → events to agents + UI alerts.
- [ ] Validation: send encrypted email → receive → decrypt. Verify Autocrypt key exchange. Test strict mode rejection of unknown keys.

### 5.2 — ferro-extract
- [ ] Deterministic parsers for standard MIME types with RFCs only (no ML, no heuristics).
- [ ] `text/calendar` (ICS) → `CalendarEvent` struct (summary, start, end, location, attendees, status).
- [ ] `multipart/report` (DSN) → `DeliveryStatus` struct (original recipient, action, status code).
- [ ] MCP tools: `ferro_get_calendar_events(msg_id)`, `ferro_get_delivery_status(msg_id)`.
- [ ] Validation: parse real-world calendar invites from Google Calendar, Outlook, Fastmail. Parse bounce reports from major providers.

### 5.3 — InferenceProvider implementations
- [ ] Trait defined in `ferro-core`. Implementations as adapters:
  - [ ] `OllamaProvider` — connects to local Ollama instance.
  - [ ] `LlamaCppProvider` — connects to llama.cpp server.
  - [ ] `ClaudeProvider` — Anthropic API (requires user API key).
  - [ ] `OpenAIProvider` — OpenAI-compatible API.
- [ ] Configuration in `config.toml`:
  ```toml
  [inference]
  provider = "ollama"
  model = "llama3.2"
  endpoint = "http://localhost:11434"
  ```
- [ ] Validation: each provider classifies, summarizes, and embeds a test email correctly.

### 5.4 — Built-in agents
- [ ] **Triage agent:** Subscribes to `NewMail`. Classifies via InferenceProvider (`classify(headers + snippet, [urgent, fyi, newsletter, receipt, notification])`). Writes `ferro:category` annotation. Optionally auto-labels.
- [ ] **Summarizer agent:** On thread view, generates summary via InferenceProvider. Writes `ferro:summary` annotation. Cached in SQLite. Invalidated on new thread message.
- [ ] **Action extractor agent:** Extracts deadlines, action items, links from message bodies. Writes `ferro:actions` annotation as structured JSON.
- [ ] All built-in agents use the same MCP protocol as external agents. No special access. Can be disabled or replaced by user.
- [ ] Validation: triage agent classifies 100 emails with >80% accuracy. Summarizer generates useful thread summaries. Actions extracted match manual review.

**Exit criteria:** Encrypted email works end-to-end. Calendar invites parsed. Inference providers connected. Built-in agents triaging, summarizing, and extracting actions from real email.

---

## Phase 6: Polish & Hardening

**Goal:** Production-grade reliability, performance, and user experience.

### 6.1 — Performance
- [ ] Benchmark suite: initial sync time (10k, 50k, 100k messages), search latency (p50, p95, p99), UI frame time, memory usage idle/active.
- [ ] Optimize hot paths: Tantivy indexing throughput, SQLite batch insert, Maildir write parallelism.
- [ ] Binary size audit: LTO, `strip`, `opt-level = "s"`, dependency tree pruning. Target: <30MB.
- [ ] Memory budget enforcement: <50MB RAM idle with 5 accounts.

### 6.2 — Error handling & recovery
- [ ] Comprehensive error types per crate. No `unwrap()` in production paths.
- [ ] Graceful degradation: sync failure on one account doesn't affect others. Tantivy corruption → rebuild from Maildir. SQLite corruption → rebuild from Maildir.
- [ ] `ferro doctor` CLI: health check (daemon running? socket permissions? DB integrity? index consistent? keyring accessible?).

### 6.3 — Testing
- [ ] Unit tests per crate (target: >80% coverage on core logic).
- [ ] Integration tests: mock JMAP server, mock IMAP server (adversarial), concurrent agent stress test.
- [ ] Fuzz testing: MIME parser, IMAP framing, HTML sanitizer.
- [ ] End-to-end tests: full workflow (add account → sync → read → compose → send → verify).
- [ ] CI: all tests on every PR. Fuzz targets on nightly.

### 6.4 — UI polish
- [ ] Theme system (dark/light, user-customizable via TOML).
- [ ] Multi-account sidebar with silo color coding.
- [ ] Message list: thread grouping, inline attachment previews, unread badge counts.
- [ ] Keyboard shortcut cheatsheet overlay.
- [ ] Notification integration (desktop notifications via `notify-rust`).

### 6.5 — Documentation
- [ ] `ferro help` comprehensive CLI help.
- [ ] Man pages for `ferro`, `ferro-daemon`.
- [ ] Agent developer guide: "Build your first Ferro agent in 10 minutes."
- [ ] User guide: setup, account configuration, keybindings, automations.

**Exit criteria:** All benchmarks pass. <30MB binary. <50MB RAM idle. No panics under stress. Comprehensive test suite green. Documentation complete.

---

## Phase 7: Beta

**Goal:** Real users on real email. Find and fix what the test suite missed.

### 7.1 — Packaging
- [ ] Nix package (primary).
- [ ] Arch Linux AUR package.
- [ ] Debian/Ubuntu `.deb`.
- [ ] Windows `.msi` installer.
- [ ] Portable binary (single-file, no installer).

### 7.2 — Beta program
- [ ] Public GitHub repo with beta releases.
- [ ] Issue tracker for bug reports.
- [ ] Telemetry: opt-in, anonymous, crash reports only. No email content ever.
- [ ] Target: 50-100 beta users across Linux (Wayland + X11) and Windows.

### 7.3 — Compatibility testing
- [ ] JMAP: Fastmail, Stalwart, Cyrus, Apache James.
- [ ] IMAP: Gmail, Outlook/M365, AWS WorkMail, Yahoo, Zoho, ProtonMail Bridge, Dovecot, generic IMAP.
- [ ] Edge cases: non-ASCII folder names, massive attachments, deeply nested MIME, broken servers that lie about capabilities.

### 7.4 — Security audit
- [ ] External review of: HTML sanitization pipeline, MCP permission enforcement, credential storage, Zig parser memory safety.
- [ ] Penetration test: malicious email crafted to escape sandbox, malicious agent crafted to exfiltrate data.
- [ ] Fix all findings before GA.

**Exit criteria:** 50+ beta users. All major email providers tested. No critical bugs open. Security audit passed.

---

## Phase 8: General Availability (v1.0)

**Goal:** Ship it.

### 8.1 — Release
- [ ] Stable release on GitHub.
- [ ] Package managers updated.
- [ ] Landing page at `ferro.email` (or chosen domain).
- [ ] Launch blog post / HN post.

### 8.2 — Agent ecosystem kickstart
- [ ] Publish 3-5 example agents (triage, auto-responder, CRM sync, calendar sync, Slack bridge).
- [ ] `ferro-sdk` published to crates.io and PyPI.
- [ ] Agent directory on the website.

### 8.3 — Community
- [ ] Contributing guide.
- [ ] Agent developer Discord/Matrix.
- [ ] Issue triage process.

**Exit criteria:** v1.0 shipped. SDK published. Agent ecosystem seeded. Community channels live.

---

## Post-v1.0 Horizon

Planned but not scheduled. Prioritized by user demand:

- [ ] **Mobile companion app** — read-only Ferro client for quick triage on the go.
- [ ] **Multi-device sync** — sync Ferro-specific state (annotations, agent labels) between machines via Maildir flags or a dedicated sync protocol.
- [ ] **Plugin system** — dynamic loading of third-party crates as Ferro extensions.
- [ ] **JMAP server push** — subscribe to JMAP EventSource for instant push without polling.
- [ ] **S/MIME** — in addition to OpenPGP.
- [ ] **CalDAV/CardDAV** — contact and calendar sync alongside email.
- [ ] **Collaborative silos** — shared silo access for teams (e.g., support@ inbox).
