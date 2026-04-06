# Ferro

An email operating system. Local-first engine, daemon, and agent protocol.

## Docs

- [PHILOSOPHY.md](PHILOSOPHY.md) — Project axioms and tenets.
- [ARCHITECTURE.md](ARCHITECTURE.md) — Full technical spec, crate map, security model.
- [ROADMAP.md](ROADMAP.md) — Phase 0→8 plan from prototype to production.

## Build

```sh
cargo build --release
```

## Constraints

- JMAP first, IMAP second. Fastmail is the test target.
- Maildir++ is the source of truth. SQLite is an index, not the store.
- Silo isolation is physical: separate `.db` files per silo. Never open a silo DB the requesting agent doesn't have permission for.
- MIME parser is pure Rust (winnow). Zig is only for IMAP wire framing (Phase 4).
- Embedded wry webview, not Tauri. HTML must be sanitized before injection: strip `<script>`, `<meta http-equiv>`, `<link>`, remote URLs.
- Cap'n Proto for daemon ↔ UI IPC. Not gRPC, not JSON-RPC.
- All SQL via parameterized queries. No string interpolation.
- No `unwrap()` or `expect()` in production code paths.
- Credentials in OS keyring (`libsecret`/Credential Manager). Never in plaintext files.
- All Maildir file opens use `O_NOFOLLOW`. Resolved paths validated under account root.
- Tantivy: only the `IndexWriter` thread can call `commit()`. Query path signals the writer via channel.
- Zig (when used): build with `-Doptimize=ReleaseSafe`, not ReleaseFast.
