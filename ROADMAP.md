# Ferro — Roadmap

From prototype to production. Every phase has a clear goal, deliverables, validation criteria. No phase is skipped. No feature is deferred to "someday" — everything lives in a phase, the horizon, or in [ARCHITECTURE.md](ARCHITECTURE.md) as part of the ideal end state.

See [PHILOSOPHY.md](PHILOSOPHY.md) for axioms. See [ARCHITECTURE.md](ARCHITECTURE.md) for the full technical spec.

**Architecture defines the ideal final product. This roadmap defines the order things ship. Deferring is not deletion.**

**Priority order:** IMAP users in browsers, with CLI access for local agents like Claude Code, are the first audience. A working web-based email client for Gmail, AWS WorkMail, and Spacemail ships before JMAP, the full agent runtime, the native Tauri shell, or any other secondary path. The `MailProvider` trait is still designed with JMAP semantics — IMAP adapts *up* to that abstraction — so nothing is thrown away when JMAP ships later.

---

## Phase 0: Foundation Validation

**Goal:** Prove the riskiest single piece before writing product code.

### 0.1 — Web-render-of-email spike
- [ ] Stand up `ferro-daemon` with an HTTP endpoint at `127.0.0.1:7878`.
- [ ] Hardcode a real `.eml` file path. Daemon parses it with a stub `ferro-parser`, sanitizes the HTML, serves a single page that renders the message in an `<iframe sandbox="">` with strict CSP.
- [ ] Open it in Firefox/Chrome on Linux, macOS, and Windows. Verify: the email renders, no remote images load, no JS executes, no navigation works.
- [ ] **If it works** → proceed to Phase 1.
- [ ] **If it doesn't** → diagnose before any other work begins. The whole architecture rests on "daemon serves static web frontend that renders email safely in an iframe." If that's broken, everything downstream breaks.

### 0.2 — Nix dev environment
- [ ] `flake.nix` fully working: Rust toolchain, SQLite, pkg-config, Bun.
- [ ] `direnv allow` drops into a complete build environment.
- [ ] CI pipeline (GitHub Actions) builds for Linux, macOS, and Windows from day one.

### 0.3 — Workspace skeleton
- [ ] **Decide and lock the `ferro-web` layout**: either (a) `crates/ferro-web/` with a `frontend/` subdirectory containing the SvelteKit project, or (b) a standalone `frontend/` at the workspace root with a thin `crates/ferro-web/` Rust crate that bundles the build output. This decision must not be deferred — changing the layout after Phase 1 starts is expensive.
- [ ] Crate `Cargo.toml` files for the engine + daemon + CLI + frontend layout.
- [ ] Each crate compiles (empty `lib.rs` / `main.rs` stubs).
- [ ] `cargo build` succeeds. `cargo test` succeeds (zero tests, zero failures).
- [ ] `bun install` in the frontend directory succeeds on Linux, macOS, and Windows.

**Exit criteria:** Daemon serves a hardcoded sanitized email to a real browser tab on all three platforms. Workspace compiles. CI green on Linux + macOS + Windows.

---

## Phase 1: Core Engine + IMAP + CLI

**Goal:** Sync email from Gmail, AWS WorkMail, and Spacemail via IMAP. Store locally. Query via CLI. **Claude Code can already use the CLI to search and read your email at the end of this phase.**

The `MailProvider` trait uses JMAP-native semantics (`fetch_deltas`, `push_local_changes`, `watch`, `execute_batch`). The IMAP adapter conforms *up* to this abstraction — when JMAP ships in Phase 5, the trait is already correct.

### 1.1 — ferro-core
- [ ] `MailProvider` trait (JMAP-first semantics).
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
- [ ] **Maildir writer:** Atomic write to `tmp/`, move to `new/` → `cur/`. Path sanitization. `O_NOFOLLOW`. Mapping table in SQLite.
- [ ] **Per-silo SQLite databases:** `ferro.db` (global config), `{silo}.db` (folders, messages, flags, sync state). WAL mode. FK constraints. Parameterized queries only (linted).
- [ ] **Sync state table:** `(account_id, entity_type, state_token, updated_at)`.
- [ ] **Tantivy integration:** Per-silo index. `add_document()` on insert (µs). Background commit every 500ms. Flush-on-query via signal to writer thread.
- [ ] **Intent log:** `intents` table. Log before mutate. Replay on startup. `ferro fsck` CLI command.
- [ ] Validation: concurrent read/write stress test. Crash recovery test (kill -9 mid-write, restart, verify consistency). Cross-silo leak test (must be physically impossible).

### 1.4 — ferro-imap + ferro-sync
- [ ] **ferro-imap:** Custom IMAP client (Tokio + rustls). `ImapAdapter` implements `MailProvider`.
- [ ] IDLE monitoring (one sub-task per folder via `JoinSet`).
- [ ] CONDSTORE / QRESYNC for efficient delta sync.
- [ ] OAuth2 for Gmail. Standard auth for AWS WorkMail, Spacemail.
- [ ] **ferro-sync:** `AccountSyncActor` with `SyncStrategy::Imap` and `FolderConnectionPool`. Phased initial sync (envelopes newest-first → bodies → deep index). Conflict resolution (server-authoritative).
- [ ] Validation: connect to real Gmail, AWS WorkMail, and Spacemail accounts → full initial sync → delta sync on new mail → verify Maildir + SQLite + Tantivy all consistent. Mock IMAP server that randomly drops connections, reorders UIDs, sends malformed responses — must pass without panics.

### 1.5 — ferro-daemon + ferro-pipe + auth (CLI is the first agent surface)
- [ ] **ferro-daemon:** Process lifecycle (daemonize, PID file, signal handling). HTTP/WS server on configurable bind (default `127.0.0.1:7878`). Wires together: sync engine + store + event dispatch.
- [ ] **Auth (single-user):**
  - [ ] On first run, generate a random 32-byte token, write it to `~/.local/share/ferro/token` (or platform equivalent) at file mode `0600`.
  - [ ] Daemon issues `ferro_auth` cookie on `POST /auth` when the request body matches the token. Cookie attributes: `HttpOnly`, `SameSite=Strict`, `Path=/`, `Max-Age=2592000` (30 days), `Secure` flag set when `X-Forwarded-Proto: https` is present (for reverse-proxy TLS).
  - [ ] All other HTTP/WS endpoints require the cookie. Reject requests where the `Origin` header doesn't match the configured bind (CSRF mitigation in addition to SameSite).
  - [ ] CLI authenticates by reading the token file directly and `POST`ing it to `/auth` to obtain a session cookie (stored in `~/.config/ferro/session.cookie`, also `0600`).
  - [ ] First-run flow: daemon detects no token file → generates one → writes it → opens default browser to `http://127.0.0.1:7878/setup?token=...` (token in URL fragment, consumed once). Browser sets the cookie and discards the URL fragment.
  - [ ] `ferro reset-token` rotates the token: generate new token → invalidate old token after a 5-minute grace period → CLI re-reads file and re-authenticates → browser cookie expires naturally and re-auths via setup flow.
- [ ] **ferro-pipe:** CLI binary. `ferro sync` (trigger sync). `ferro query "from:X unread"` (SQLite + Tantivy). `ferro read MSG_ID` (read from Maildir, parse, output). `ferro folders` (list folders). `ferro events --since=...` (subscribe to events). `ferro reset-token` (rotate auth). JSON output for piping to `jq`.
- [ ] **Validation: install Ferro on a fresh machine, configure one IMAP account, start the daemon, then point Claude Code at the CLI and ask "what did my boss email me about this week." It works end-to-end. CLI authenticates via the local token file with no manual setup. A second `curl` from a different terminal gets `401` without the token.**

**Exit criteria:** Full IMAP sync works against Gmail, AWS WorkMail, Spacemail. Email stored in Maildir + SQLite + Tantivy. CLI can query, read, pipe, and stream events. Daemon runs as a background service with bearer-token auth in place. Local agents (Claude Code, any subprocess-spawning agent) can use the CLI immediately — no manual auth setup, the CLI reads the token file and handles authentication automatically. **Crash recovery: kill the daemon with `kill -9` mid-sync → restart → sync resumes from the last committed state token, no data loss, no orphaned `.eml` files in `new/`.** **First dogfooding milestone reached.**

---

## Phase 2: Web Client (Svelte via Daemon)

**Goal:** A browser-based three-pane email client served by the daemon. **Daily-driver milestone for the developer.**

Same Svelte codebase will later be packaged by Tauri in Phase 4 — there is no separate "desktop UI." One frontend, two distribution forms.

### 2.1 — ferro-web (Svelte shell)
- [ ] SvelteKit project in `frontend/` (or `crates/ferro-web/frontend/`). Bun as the JS runtime/package manager.
- [ ] shadcn-svelte + Tailwind for components and styling.
- [ ] Static export build (`bun run build` → `dist/`). Daemon includes the assets via `include_dir!` macro and serves them at `/`.
- [ ] Three-pane layout: sidebar (account tree, folder list with unread counts), message list (virtualized scrolling for 10k+ rows), reading pane.
- [ ] Connects to daemon via HTTP (commands) + WebSocket (events).
- [ ] Schema sharing: Rust types in `ferro-core` exported to TypeScript via `ts-rs` or `specta`.
- [ ] Folder navigation, message selection, flag toggling (read/unread, starred).
- [ ] Search bar → queries Tantivy via daemon → results in message list.
- [ ] Keyboard-driven: `j`/`k` navigation, `/` search, `a` archive, `r` reply.
- [ ] Sync status indicator. Indexing progress bar.

### 2.2 — Reading pane (sandboxed iframe)
- [ ] HTML email rendered inside `<iframe sandbox="">` with strict CSP delivered via custom URI scheme.
- [ ] 6-layer sandbox in browser-served mode (process isolation provided by user's browser, not Ferro): iframe `sandbox=""`, CSP, JS disabled, navigation blocked, sanitization, no remote URLs.
- [ ] Plain text fallback rendering for messages without HTML.
- [ ] Remote image blocking with per-message "load images" button.

### 2.3 — Web frontend wiring against the auth layer
*Auth itself ships in Phase 1.5 (single-user, httpOnly cookie). Phase 2.3 just wires the Svelte frontend against it.*
- [ ] Svelte app sends the `ferro_auth` cookie automatically on every fetch + WebSocket request (browser default behavior for same-origin httpOnly cookies).
- [ ] On `401 Unauthorized`, Svelte redirects to `/setup` to consume the URL fragment token and re-auth.
- [ ] No JavaScript code touches the token. The cookie is invisible to the frontend by design (HttpOnly).
- [ ] Validation: open Ferro in a fresh browser → land on `/setup` → token consumed from URL fragment → cookie set → all subsequent requests authenticated → reload the page → still authenticated (cookie persists) → `ferro reset-token` from CLI → next request returns 401 → redirect to setup → re-auth.

**Exit criteria:** Open Ferro in your browser, browse folders across Gmail/AWS WorkMail/Spacemail, read HTML email securely, search, navigate. Silo isolation keeps accounts separate. **The frontend reconnects gracefully when the daemon restarts** — kill the daemon while the browser tab is open, restart it, the UI recovers without a manual page reload (within 30 seconds, with a visible "reconnecting..." status). Daily-driver achieved for *reading* email. (Composing/sending comes in Phase 3.)

---

## Phase 3: Outbound (SMTP + Composer)

**Goal:** Ferro is a full email client, not just a reader. You can compose, reply, forward, and send.

### 3.1 — ferro-web composer
- [ ] Svelte-native compose page. To/Cc/Bcc fields with address autocomplete (from sender history in SQLite).
- [ ] Plain text and HTML composition. Markdown → HTML conversion.
- [ ] Attachment picker with drag-and-drop.
- [ ] Reply / reply-all / forward with proper quoting.
- [ ] Drafts saved to silo SQLite + Maildir, auto-save on edit.

### 3.2 — ferro-smtp
- [ ] SMTP client (Tokio + rustls). TLS required.
- [ ] DKIM signing per-account (key stored in OS keyring).
- [ ] Persistent send queue in silo SQLite. Exponential backoff on failure.
- [ ] DSN (bounce) parsing → `SendBounced` event on the event bus.
- [ ] Validation: compose email in browser → send → verify delivery. Simulate server failure → verify retry. Parse bounce → verify event.

**Exit criteria:** Full read + compose + send across all three IMAP providers. Ferro is the developer's primary email client by the end of this phase. **Send queue persists across daemon crashes:** crash the daemon between draft creation and `SendApproved` → restart → pending sends retry on schedule, no double-sends, no lost drafts.

---

## Phase 4: Tauri Native Shell + Free Install Polish

**Goal:** Ship Ferro as a real native app on Linux, macOS, and Windows. Same Svelte frontend, packaged inside a Tauri shell. Free install polish for all three platforms; paid signing/notarization deferred to the horizon.

### 4.1 — ferro-tauri (native shell)
- [ ] Tauri 2.x project wrapping the Svelte frontend.
- [ ] Native window, native menu bar, system tray with quick actions (open, sync, quit).
- [ ] Native notifications via Tauri Notification plugin.
- [ ] Same Svelte codebase as Phase 2 — Tauri loads the build output as the webview content.
- [ ] HTML email rendering retains 7-layer sandbox in Tauri context (Tauri controls the platform webview, so process isolation and WebKit sandbox are under Ferro's control again).
- [ ] Cross-platform: tauri-bundler builds `.dmg` (Mac), `.msi` and `.exe` installer (Windows), and Linux packages from one codebase.
- [ ] **Daemon sidecar lifecycle:**
  - [ ] On app start, detect existing daemon on configured port: if found and auth matches, connect to it; if found but auth differs, spawn own daemon on ephemeral port; if not found, spawn own daemon on configured port.
  - [ ] On app quit, send `SIGTERM` to spawned daemon (only if Tauri spawned it), wait 5s, send `SIGKILL`. Pre-existing daemons left running.
  - [ ] On daemon crash, frontend shows "reconnecting..." status; Tauri attempts respawn with exponential backoff, max 3 restarts per 60s before fatal error.
  - [ ] On port conflict, retry with ephemeral port.
- [ ] **Single-instance enforcement** via `tauri-plugin-single-instance`: relaunching the app focuses the existing window instead of spawning a duplicate.
- [ ] Validation: kill the daemon process while the Tauri app is running → frontend reconnects automatically. Force-quit the Tauri app → no orphaned daemon process. Launch Tauri while a systemd headless daemon is already running on the same port with the same token → Tauri connects to it without spawning a duplicate.

### 4.2 — Free install polish per platform
- [ ] **Linux:** `.deb` (Debian/Ubuntu), `.rpm` (Fedora/RHEL), AppImage (distro-agnostic). systemd user service unit included for the headless daemon mode. AUR package optional.
- [ ] **macOS:** Unsigned `.dmg`. User goes through "right-click → Open" once to bypass Gatekeeper warning. Launchd plist for headless daemon mode.
- [ ] **Windows:** Unsigned `.exe` installer or portable. SmartScreen warns ("More info → Run anyway") on first launch. Acceptable for early adopters.
- [ ] All three platforms produce installers via `cargo-dist` + `tauri-bundler` in CI on every release.

**Exit criteria:** Download a `.dmg` / `.deb` / `.exe`, install Ferro, launch it from your dock/start menu, see your email. Native app feel. Cross-platform from one codebase. Early adopters can install with a single download.

---

## Phase 5: JMAP + Protocol Hardening

**Goal:** Add Fastmail/JMAP support. Optimize IMAP wire framing. Verify sender authenticity.

### 5.1 — ferro-jmap
- [ ] JMAP client over `reqwest`. Session discovery (`.well-known/jmap`). `Email/get`, `Email/changes`, `Email/query`, `Mailbox/get`, `Mailbox/changes`. OAuth2 + bearer token auth. Fastmail as test target.
- [ ] `SyncStrategy::Jmap` in `AccountSyncActor`. Delta sync via state tokens.
- [ ] Validation: connect to real Fastmail account → full initial sync → delta sync on new mail → verify Maildir + SQLite + Tantivy all consistent.

### 5.2 — Zig IMAP wire framing
- [ ] `zig/imap-framing/`: streaming byte-level state machine.
- [ ] TCP read framing, IMAP literal handling (`{N}\r\n<N bytes>`), continuation parsing, response tokenization.
- [ ] Ring buffer management. Incremental parsing across fragmented TCP segments.
- [ ] C-ABI export. Consumed by `ferro-imap` via FFI.
- [ ] Built with `-Doptimize=ReleaseSafe` (bounds checks preserved).
- [ ] Fuzz-tested with adversarial IMAP response corpus.

### 5.3 — ferro-authn
- [ ] DKIM signature verification on every inbound message.
- [ ] SPF record checking (DNS lookups against Received headers).
- [ ] DMARC alignment validation.
- [ ] Results stored per-message: `auth_results: { dkim, spf, dmarc }` each `pass|fail|none`.
- [ ] UI integration: verified badge / warning icon on message header.

**Exit criteria:** Fastmail syncs via JMAP. IMAP wire framing optimized via Zig. DKIM/SPF/DMARC verified on every message.

---

## Phase 6: Agent Protocol

**Goal:** Any MCP client can connect to Ferro and operate on email with typed, permissioned tools. Approval queue, event streaming, multi-agent coordination — everything beyond what the CLI already gives you.

### 6.1 — ferro-mcp
- [ ] MCP server implementation (using `rmcp` SDK).
- [ ] All read tools: `ferro_search`, `ferro_get_message`, `ferro_get_thread`, `ferro_list_folders`, `ferro_list_attachments`, `ferro_get_attachment`, `ferro_get_sender_history`, `ferro_stream_events`.
- [ ] All write tools: `ferro_move`, `ferro_label`, `ferro_archive`, `ferro_draft_reply`, `ferro_compose`, `ferro_send`, `ferro_delete`, `ferro_batch`.
- [ ] Coordination tools: `ferro_claim`, `ferro_release`, `ferro_set_annotation`, `ferro_get_annotations`.
- [ ] Meta tools: `ferro_who_am_i`, `ferro_request_escalation`, `ferro_get_audit_log`, `ferro_undo`.
- [ ] Transport: stdio (for local agents) + SSE (for remote/web agents).

### 6.2 — ferro-agent
- [ ] **Event bus:** Typed events (`NewMail`, `MailDeleted`, `MailMoved`, `FlagChanged`, `LabelChanged`, `DraftCreated`, `SendApproved`, `SendRejected`, `EscalationResponse`, `SyncError`, `AgentActionCompleted`). Topic filtering. Per-agent cursors (at-least-once delivery). Backpressure with `CursorReset`.
- [ ] **Permission enforcement:** Preset expansion (`readonly`, `writer`, `full`). Silo DB routing. Field-level read scoping (`HeadersOnly`, `BodyNoAttachments`, `Full`). Per-operation-class rate limits. Session TTL.
- [ ] **Approval queue:** Pending action storage. TTL with auto-reject. Batch approve/reject. Edit-before-send. Priority ordering. Bidirectional escalation responses.
- [ ] **Claim/lease:** Distributed message locking with TTL expiry.
- [ ] **Audit log:** Per-agent action history. Supports `ferro_undo`.
- [ ] Validation: two agents connect simultaneously, subscribe to events, claim messages, write annotations, submit drafts for approval. No races, no duplicate processing.

### 6.3 — ferro-sdk
- [ ] **Rust SDK:** High-level wrapper over MCP. `FerroClient::connect()`, `.search()`, `.on_new_mail(callback)`, `.label()`, `.draft_reply()`. Handles auth, cursor management, reconnection.
- [ ] **Python SDK:** `pip install ferro-sdk`. Same high-level API via `pyo3` bindings or MCP stdio bridge.
- [ ] **Scaffold CLI:** `ferro scaffold triage-agent --lang rust` generates a working template project.
- [ ] Validation: `ferro scaffold triage-agent` → edit 5 lines → agent connects and triages email.

### 6.4 — ferro-auto
- [ ] **Rules engine:** Parse `automations.toml`. Match triggers against filters.
- [ ] **Static actions:** `label`, `move`, `archive`, `mark_read`.
- [ ] **Pipe actions:** Fork process, pipe message JSON to stdin, parse JSON response from stdout, execute resulting actions.
- [ ] Rules run as a configured agent identity with silo-scoped permissions.
- [ ] Validation: `automations.toml` with 3 rules → new mail arrives → rules execute correctly in order → labels applied, pipe script runs.

**Exit criteria:** MCP server fully operational. External agent (Claude, Python script) connects and performs full email triage with streaming events, claim/lease, and approval queue. SDK scaffold produces a working agent in minutes. Automation rules process new mail automatically. Approval queue visible in the web UI.

---

## Phase 7: Security + Intelligence

**Goal:** E2EE, structured content extraction, inference providers, built-in agents.

### 7.1 — ferro-crypto
- [ ] OpenPGP integration via `rPGP`.
- [ ] Encrypt, decrypt, sign, verify messages.
- [ ] Autocrypt: convenience mode (auto-import keys from headers), strict mode (manual verification per-silo).
- [ ] Key management: private keys in GPG agent or OS keyring. Never on disk unencrypted. Never exposed via MCP.
- [ ] Key-change warnings → events to agents + UI alerts.
- [ ] Validation: send encrypted email → receive → decrypt. Verify Autocrypt key exchange. Test strict mode rejection of unknown keys.

### 7.2 — ferro-extract
- [ ] Deterministic parsers for standard MIME types with RFCs only (no ML, no heuristics).
- [ ] `text/calendar` (ICS) → `CalendarEvent` struct.
- [ ] `multipart/report` (DSN) → `DeliveryStatus` struct.
- [ ] MCP tools: `ferro_get_calendar_events(msg_id)`, `ferro_get_delivery_status(msg_id)`.
- [ ] Validation: parse real-world calendar invites from Google Calendar, Outlook, Fastmail. Parse bounce reports from major providers.

### 7.3 — InferenceProvider implementations
- [ ] Trait defined in `ferro-core`. Implementations as adapters:
  - [ ] `OllamaProvider` — connects to local Ollama instance.
  - [ ] `LlamaCppProvider` — connects to llama.cpp server.
  - [ ] `ClaudeProvider` — Anthropic API.
  - [ ] `OpenAIProvider` — OpenAI-compatible API.
- [ ] Configuration in `config.toml`.
- [ ] Validation: each provider classifies, summarizes, and embeds a test email correctly.

### 7.4 — Built-in agents
- [ ] **Triage agent:** Subscribes to `NewMail`. Classifies via InferenceProvider. Writes `ferro:category` annotation. Optionally auto-labels.
- [ ] **Summarizer agent:** On thread view, generates summary via InferenceProvider. Writes `ferro:summary` annotation. Cached in SQLite. Invalidated on new thread message.
- [ ] **Action extractor agent:** Extracts deadlines, action items, links from message bodies. Writes `ferro:actions` annotation as structured JSON.
- [ ] All built-in agents use the same MCP protocol as external agents. No special access. Can be disabled or replaced by user.
- [ ] Validation: triage agent classifies 100 emails with >80% accuracy. Summarizer generates useful thread summaries. Actions extracted match manual review.

**Exit criteria:** Encrypted email works end-to-end. Calendar invites parsed. Inference providers connected. Built-in agents triaging, summarizing, and extracting actions from real email.

---

## Phase 8: Polish & Hardening

**Goal:** Production-grade reliability, performance, and user experience.

### 8.1 — Performance
- [ ] Benchmark suite: initial sync time (10k, 50k, 100k messages), search latency (p50, p95, p99), UI frame time, memory usage idle/active.
- [ ] Optimize hot paths: Tantivy indexing throughput, SQLite batch insert, Maildir write parallelism.
- [ ] Binary size audit: LTO, `strip`, `opt-level = "s"`, dependency tree pruning. Target: <30MB daemon, Tauri shell adds ~10-20MB.
- [ ] Memory budget enforcement: <50MB RAM idle with 5 accounts.

### 8.2 — Error handling & recovery
- [ ] Comprehensive error types per crate. No `unwrap()` in production paths.
- [ ] Graceful degradation: sync failure on one account doesn't affect others. Tantivy corruption → rebuild from Maildir. SQLite corruption → rebuild from Maildir.
- [ ] `ferro doctor` CLI: health check (daemon running? socket permissions? DB integrity? index consistent? keyring accessible?).

### 8.3 — Testing
- [ ] Unit tests per crate (target: >80% coverage on core logic).
- [ ] Integration tests: mock JMAP server, mock IMAP server (adversarial), concurrent agent stress test.
- [ ] Fuzz testing: MIME parser, IMAP framing, HTML sanitizer.
- [ ] End-to-end tests: full workflow (add account → sync → read → compose → send → verify).
- [ ] CI: all tests on every PR. Fuzz targets on nightly.

### 8.4 — UI polish
- [ ] Theme system (dark/light, user-customizable).
- [ ] Multi-account sidebar with silo color coding.
- [ ] Message list: thread grouping, inline attachment previews, unread badge counts.
- [ ] Keyboard shortcut cheatsheet overlay.

### 8.5 — Documentation
- [ ] `ferro help` comprehensive CLI help.
- [ ] Man pages for `ferro`, `ferro-daemon`.
- [ ] Agent developer guide: "Build your first Ferro agent in 10 minutes."
- [ ] User guide: setup, account configuration, keybindings, automations.

**Exit criteria:** All benchmarks pass. <30MB daemon binary. <50MB RAM idle. No panics under stress. Comprehensive test suite green. Documentation complete.

---

## Phase 9: Beta

**Goal:** Real users on real email. Find and fix what the test suite missed.

### 9.1 — Beta program
- [ ] Public GitHub repo with beta releases.
- [ ] Issue tracker for bug reports.
- [ ] Telemetry: opt-in, anonymous, crash reports only. No email content ever.
- [ ] Target: 50-100 beta users across Linux (Wayland + X11), macOS, and Windows.

### 9.2 — Compatibility testing
- [ ] JMAP: Fastmail, Stalwart, Cyrus, Apache James.
- [ ] IMAP: Gmail, Outlook/M365, AWS WorkMail, Yahoo, Zoho, ProtonMail Bridge, Dovecot, generic IMAP.
- [ ] Edge cases: non-ASCII folder names, massive attachments, deeply nested MIME, broken servers that lie about capabilities.

### 9.3 — Security audit
- [ ] External review of: HTML sanitization pipeline, MCP permission enforcement, credential storage, Zig parser memory safety, Tauri IPC surface.
- [ ] Penetration test: malicious email crafted to escape sandbox, malicious agent crafted to exfiltrate data.
- [ ] Fix all findings before GA.

**Exit criteria:** 50+ beta users. All major email providers tested. No critical bugs open. Security audit passed.

---

## Phase 10: General Availability (v1.0)

**Goal:** Ship it.

### 10.1 — Release
- [ ] Stable release on GitHub.
- [ ] Package managers updated where free (AUR, nixpkgs, Homebrew tap).
- [ ] Landing page at the chosen domain.
- [ ] Launch blog post / HN post.

### 10.2 — Agent ecosystem kickstart
- [ ] Publish 3-5 example agents (triage, auto-responder, CRM sync, calendar sync, Slack bridge).
- [ ] `ferro-sdk` published to crates.io and PyPI.
- [ ] Agent directory on the website.

### 10.3 — Community
- [ ] Contributing guide.
- [ ] Agent developer Discord/Matrix.
- [ ] Issue triage process.

**Exit criteria:** v1.0 shipped. SDK published. Agent ecosystem seeded. Community channels live.

---

## Post-v1.0 Horizon

Planned but not scheduled. Prioritized by user demand and resource availability.

- [ ] **Paid install polish.** Apple Developer Program ($99/yr) for Mac notarization → no Gatekeeper warning. Windows code-signing certificate ($200-500/yr) → no SmartScreen warning. Sparkle (Mac) and Squirrel.Windows for auto-update. Polished landing page with platform-detecting download buttons. Flatpak. This is what makes Ferro installable by genuinely non-technical users with zero friction. Gated on "we have users who need this and the recurring cost is justified."
- [ ] **Mobile companion** — PWA against the web UI over Tailscale/Wireguard for read-on-the-go. Tauri Mobile (iOS/Android) is a possible second path.
- [ ] **Multi-device sync** — sync Ferro-specific state (annotations, agent labels) between devices via Maildir flags or a dedicated sync protocol.
- [ ] **Plugin system** — dynamic loading of third-party crates as Ferro extensions.
- [ ] **JMAP server push** — subscribe to JMAP EventSource for instant push without polling.
- [ ] **S/MIME** — in addition to OpenPGP.
- [ ] **CalDAV/CardDAV** — contact and calendar sync alongside email.
- [ ] **Collaborative silos** — shared silo access for teams (e.g., support@ inbox).
