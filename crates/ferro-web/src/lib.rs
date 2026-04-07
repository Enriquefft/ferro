//! ferro-web — Svelte frontend bundler.
//!
//! This crate bundles the SvelteKit static export (built by `bun run build`)
//! into the daemon binary via `include_dir!`. The daemon mounts the resulting
//! asset registry at `/` and serves it as static content.
//!
//! Workspace layout for the SvelteKit source is decided in Phase 0.3 of the
//! roadmap and must be locked before Phase 1 starts. See ARCHITECTURE.md §7.
//!
//! Implementation lands in Phase 2 (web client).
