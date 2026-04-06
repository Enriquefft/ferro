# Ferro — Philosophy

## Project Axioms

These are not aspirations. They are the ground truths that every architectural and implementation decision is measured against.

### 1. Dev time is not the constraint. Decision quality is.

One person orchestrating AI agent swarms is equivalent to 10+ senior engineers working in parallel. Labor is solved. The bottleneck is **what to build and how to structure it** — not whether we have the hands to build it.

This means: never cut a corner because "it would take too long." Never pick the easy path over the correct path. Never ship something half-done because of timeline pressure. The only valid reason to simplify is that simpler is *better*, not that simpler is *faster*.

### 2. We are building for 2026 and beyond.

The landscape in 2026: AI agents are primary consumers of software infrastructure. Local inference is commodity. JMAP is gaining real adoption. MCP is the standard agent-tool protocol. Users expect their tools to be agent-accessible out of the box.

Every decision is evaluated against where things are *going*, not where they are. If something feels overengineered for today, it's table stakes for tomorrow. We don't build for the present and retrofit for the future — we build for the future and backfill for the present.

Concretely: JMAP is built first — it's the correct protocol, the cleaner implementation, and the future. IMAP is the compatibility layer added second. Gmail not supporting JMAP doesn't change this. One provider's stubbornness doesn't dictate architecture.

### 3. Agents are the future. Build for them first.

The insight that separates Ferro from every other email client: **agents are users, not features.**

A "summarize" button is a feature. An MCP server with typed, permissioned, silo-scoped tools that any agent can connect to — that's infrastructure. Features freeze in the binary. Infrastructure creates an ecosystem.

Every architectural decision gets this test: "does this make Ferro better for agents?" If yes, it's correct even if it's harder. The GUI is the trojan horse. The agent protocol is the moat.

### 4. Perfection is the target.

We are not shipping an MVP. We are not racing to market. We are building the thing that, when someone uses it, they say: *"this is how email should have always worked."*

This means: own the critical path. If something can kill the product — IMAP sync, MIME parsing, rendering security, agent permissions — we build it from scratch and own every byte. Dependencies are for the non-critical path. The hard parts are where the value lives.

### 5. Local-first is the correct architecture.

Not for ideological reasons. Because it's **technically superior for an agent world.**

Agents need fast, structured, permissioned access to data. That means local storage, local indexing, local queries. Sub-10ms search doesn't come from a round-trip to a server — it comes from Tantivy on your disk. Silo isolation doesn't come from an API policy — it comes from foreign key constraints in your local SQLite.

Local-first also means: your data is yours. No cloud dependency. No subscription. No company shutdown risk. The binary runs, the daemon syncs, the data stays.

### 6. The protocol is the product.

The GUI is what you see. The protocol is what matters.

If Ferro only ships a beautiful email client, it's competing with Superhuman, Spark, and Thunderbird — a red ocean. If Ferro ships the **standard way for AI agents to interact with email**, it's a category of one.

Build the protocol right. The ecosystem builds itself.

---

## Product Tenets

Derived from the axioms above. These resolve specific design tensions.

1. **The machine is the source of truth, not the server.** Maildir on disk. SQLite is an index. If the DB corrupts, email survives. `grep` works. `rsync` is backup. No lock-in.

2. **Isolation is a schema constraint, not a UI convention.** Silos enforced by foreign keys. Agents physically cannot see data outside their granted silos.

3. **Email is untrusted input.** Sandboxed webview. Strict CSP. Tracking blocked by default. Opening an email is never a risk.

4. **Design for where the protocol is going.** JMAP semantics internally. IMAP as compatibility adapter. When the ecosystem tips, we're already native.

5. **Correctness first, then speed.** The Zig parser is fast because it's correct, not because it cuts corners. Handle every edge case, then optimize.

6. **Plain text over GUIs for configuration.** `config.toml`, `agents.toml`, `keys.toml`. Version-controllable. Scriptable. No settings menus.
