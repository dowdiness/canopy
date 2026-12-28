# Development

Guides for working on Canopy itself. Choose a task from the
[Documentation Index](../README.md#before-making-changes), or browse the
references here as needed.

## API / integration (also useful for users of the library)

- **[API Reference](API_REFERENCE.md)** — high-level MoonBit API overview
  (`SyncEditor`, `ProjNode`, etc.).
- **[JS Integration Guide](JS_INTEGRATION.md)** — using the editor from
  JavaScript / the web.
- **[Tree Editing Manual](TREE_EDIT_MANUAL.md)** — structural projectional
  editing reference.
- **[Adding a Language](ADDING_A_LANGUAGE.md)** — integrate a new language into
  the framework (uses Markdown as the reference implementation).
- **[FFI Coordinator Accessors](ffi-coordinator-accessors.md)** — why exported
  FFI accessors must route protected editor-state reads through
  `Coordinator::read_protected`.

- **[Audio DSL Reactive Foundation](audio-dsl-reactive-foundation.md)** —
  requirements and benchmark baselines for Canopy-hosted audio DSL work.
- **[GUI Layer Integration](gui-layer-integration.md)** — UI integration and
  synchronized source/structure editing.

## Day-to-day contributor workflow

- **[Workflow](workflow.md)** — development process and common commands.
- **[API Reuse](api-reuse.md)** — API discovery, one reuse record per change,
  and adoption decisions.
- **[Agent Environments](agent-environments.md)** — pi delegation roles and
  Cursor Cloud notes; read only for the applicable host.
- **[Conventions](conventions.md)** — MoonBit coding standards.
- **[MoonBit Conventions — Examples](moonbit-conventions-examples.md)** —
  concrete MoonBit coding patterns.
- **[Testing](testing.md)** — testing guide and best practices.
- **[Agent replays](../../evals/README.md)** — replay agent command failures and compare instruction changes.
- **[Ideal Tailwind Style Management](ideal-tailwind-style-management.md)** —
  Tailwind v4 recipe conventions for the Ideal editor.
- **[Module / Package Map](module-package-map.md)** — distinguish root packages,
  workspace modules, examples, and submodules.
- **[Monorepo & Submodules](monorepo.md)** — git submodule setup and daily
  cheat sheet.
- **[Rabbita fork](rabbita-fork.md)** — ownership, pinned commits, and upgrade
  procedure for Canopy's downstream Rabbita dependency.

## Process and maintenance

- **[Task tracking policy](https://github.com/dowdiness/canopy/issues/1537)** — canonical rules for issues, plans, and labels (GitHub Issue).
- **[Technical Debt](technical-debt.md)** — where debt should be fixed and how
  to retire old paths.
- **[Documentation Doctrine](documentation-doctrine.md)** — how docs in this
  repo are written and maintained.
- **[Move Contract](move-contract.md)** — how nodes are relocated across
  Canopy editors.
- **[Codex: app-server vs MCP](codex-app-server-vs-mcp.md)** — comparison of the
  two ways to drive Codex (MCP wrapper vs app-server / WebSocket control socket)
  and when to use which.

## Verification

- **[Formal Verification](formal-verification.md)** — Why3 / z3 proof workflow
  for packages marked `"proof-enabled": true`.

- **[CI/CD](../CI_CD.md)** — continuous integration and delivery.
