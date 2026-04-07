# Ferro

A self-hosted email client. Web UI for humans, CLI and MCP for agents. All frontends connect to the same daemon.

## Docs

- [PHILOSOPHY.md](PHILOSOPHY.md) — Project axioms and tenets. Under revision.
- [ARCHITECTURE.md](ARCHITECTURE.md) — Full technical spec, crate map, security model. Defines the ideal final product.
- [ROADMAP.md](ROADMAP.md) — Phased plan defining priorities. Web UI ships before native client; IMAP ships before JMAP; CLI ships before full MCP.

## Build

```sh
cargo build --release
```

## Principles

- All SQL via parameterized queries. No string interpolation.
- No `unwrap()` or `expect()` in production code paths.
- Credentials in OS keyring (`libsecret`/Credential Manager). Never in plaintext files.
- All Maildir file opens use `O_NOFOLLOW`. Resolved paths validated under account root.
- HTML must be sanitized before rendering: strip `<script>`, `<meta http-equiv>`, `<link>`, remote URLs.
- Silo isolation is physical: separate `.db` files per silo. Never open a silo DB the requesting agent doesn't have permission for.
- Maildir++ is the source of truth. SQLite is an index, not the store.
- MIME parser is pure Rust (winnow). Zig is only for IMAP wire framing.
- Trait surfaces for mail providers are JMAP-shaped. IMAP adapts up to JMAP semantics, never the reverse.
- Tantivy: only the `IndexWriter` thread can call `commit()`. Query path signals the writer via channel.
- Zig (when used): build with `-Doptimize=ReleaseSafe`, not ReleaseFast.
- Architecture defines the ideal final product. Roadmap defines what ships first. Deferring is not deletion.
