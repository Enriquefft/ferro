# Ferro — Philosophy

## Project Axioms

These are not aspirations. They are the ground truths that every architectural and implementation decision is measured against.

### 1. Dev time is not the constraint. Decision quality is.

One person orchestrating AI agent swarms is equivalent to 10+ senior engineers working in parallel. Labor is solved. The bottleneck is **what to build and how to structure it** — not whether we have the hands to build it.

This means: never cut a corner because "it would take too long." Never pick the easy path over the correct path. Never ship something half-done because of timeline pressure. The only valid reason to simplify is that simpler is *better*, not that simpler is *faster*.

### 2. We are building for 2026 and beyond.

The landscape in 2026: AI agents are primary consumers of software infrastructure. Local inference is commodity. JMAP is gaining real adoption. MCP is the standard agent-tool protocol. Users expect their tools to be agent-accessible out of the box.

Every decision is evaluated against where things are *going*, not where they are. If something feels overengineered for today, it's table stakes for tomorrow. We don't build for the present and retrofit for the future — we build for the future and backfill for the present.

Concretely: the mail-provider trait is shaped around JMAP semantics — it's the cleaner mental model and the protocol heading forward. IMAP adapts *up* to that shape. Implementation order is driven by the providers we actually use (today: IMAP — Gmail, Spacemail, AWS WorkMail). Gmail not supporting JMAP doesn't change the trait design. One provider's stubbornness dictates implementation order, not architecture.

### 3. Agents are the future. Build for them first.

The insight that separates Ferro from every other email client: **agents are users, not features.**

A "summarize" button is a feature. An agent-accessible **command surface** — exposed via CLI, MCP, library API, or any other transport — with typed, permissioned, silo-scoped operations that any agent can call: that's infrastructure. Features freeze in the binary. Infrastructure creates an ecosystem.

Every architectural decision gets this test: "does this make Ferro better for agents?" If yes, it's correct even if it's harder. The GUI is the trojan horse. The command surface is the moat.

### 4. Perfection is the target.

We are not shipping an MVP. We are not racing to market. We are building the thing that, when someone uses it, they say: *"this is how email should have always worked."*

This means: own the critical path. If something can kill the product — IMAP sync, MIME parsing, rendering security, agent permissions — we build it from scratch and own every byte. Dependencies are for the non-critical path. The hard parts are where the value lives.

### 5. The engine runs where the agents are.

This is not an ideological commitment to "local-first." It is a structural consequence of axiom 3.

Local agents — Claude Code, MCP clients, shell scripts, anything running on a machine you control — need low-latency, structured, permissioned access to email data. That means the engine, the storage, and the index live on hardware the agents can reach over a local transport (stdio, Unix socket, loopback HTTP). Sub-10ms search doesn't come from a round-trip to a server; it comes from Tantivy on a disk the agent can reach. Silo isolation doesn't come from an API policy; it comes from foreign key constraints in a SQLite file the daemon controls.

The constraint is not "must be on the same physical chassis as the user's keyboard." It is "must be reachable by the agents that need it, with no third party in the path." For most users that's their own laptop. For some it's a NUC on their LAN, or a VPS they own. The deployment shape is flexible; the *colocation of engine and agent* is not.

Downstream consequences fall out of this for free: data on infrastructure you control, no cloud dependency, no subscription, no shutdown risk. These are nice properties — they are not separate commitments to defend.

### 6. The command surface is the product.

The GUI is what you see. The command surface is what matters.

If Ferro only ships a beautiful email client, it's competing with Superhuman, Spark, and Thunderbird — a red ocean. If Ferro ships **a typed, permissioned, multi-transport command surface that any agent or human can drive** — CLI, MCP, library API, HTTP/WS for the web UI — it's a category of one.

The command surface is the engine's API to the world. Transports are how you reach it. CLI is one. MCP is another. The web UI is a third. They all share the same operations, the same permission model, the same audit log. Build the surface right. Transports are cheap. The ecosystem builds itself.

---

## Product Tenets

Derived from the axioms above. These resolve specific design tensions.

1. **The machine is the source of truth, not the server.** Maildir on disk. SQLite is an index. If the DB corrupts, email survives. `grep` works. `rsync` is backup. No lock-in.

2. **Isolation is a schema constraint, not a UI convention.** Silos enforced by foreign keys. Agents physically cannot see data outside their granted silos.

3. **Email is untrusted input.** Sandboxed webview. Strict CSP. Tracking blocked by default. Opening an email is never a risk.

4. **Design for where the protocol is going.** JMAP semantics internally. IMAP as compatibility adapter. When the ecosystem tips, we're already native.

5. **Correctness first, then speed.** The Zig parser is fast because it's correct, not because it cuts corners. Handle every edge case, then optimize.

6. **Plain text over GUIs for configuration.** `config.toml`, `agents.toml`, `keys.toml`. Version-controllable. Scriptable. No settings menus.
