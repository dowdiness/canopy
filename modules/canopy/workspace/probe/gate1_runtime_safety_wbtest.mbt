// Shared-runtime safety probe — P0a gate #1.
//
// Workspace-mode hypothesis (docs/research/2026-05-22-spec-aware-workspace.md
// Appendix B P0a #1 + Appendix C #1): two editors might share a single
// `@incr.Runtime` so cross-editor reactive dependencies (workspace dep-graph
// MemoMap reading both editors' projection memos, etc.) can join one graph.
//
// Current public editor constructors can share a runtime:
// - `new_lambda_editor(..., parent_runtime=shared)` (`lang/lambda/companion/lambda_editor.mbt:150-200`)
// - `new_markdown_editor(..., parent_runtime=shared)` (`lang/markdown/companion/markdown_companion.mbt:7-17`)
// - `new_json_editor(..., parent_runtime=shared)` (`lang/json/companion/json_companion.mbt:8-18`)
// - `SyncEditor::new_with_builder(..., parent_runtime=...)` (`editor/sync_editor.mbt`)
//
// The shared-runtime probe still keeps both positive and control paths:
// the positive path uses explicit runtime threading; the control path drops it
// to validate each behavior against the shared-vs-fresh runtime split.
//
// Codex pre-impl review 2026-05-23 (5 load-bearing findings, all reflected
// in the test design below):
//   (a) per-cell liveness via `Runtime::cell_info` returning None — NOT
//       aggregate cell count; disposed slots don't shrink storage arrays
//       (loom/incr/cells/runtime.mbt:300-314, introspection.mbt:86-119).
//   (b) Two-of-the-same-grammar for §B/§C — confounder-free; mixing Lambda
//       + Markdown adds type-plumbing surface that obscures the runtime
//       behavior question. (Probe uses two JSON parsers — same property,
//       avoids adding a Lambda grammar import to the probe pkg.)
//   (c) `parser.source()` as the cross-editor observable — minimal-noise
//       Memo[String] surface; `cached_proj_node` pulls in a much larger
//       projection-tree subgraph that mudgs the GC verdict (parser.mbt:133-136).
//   (d) `Runtime::gc()` is synchronous mark+sweep (loom/incr/cells/internal/kernel/gc.mbt:113-128)
//       but drains pending broadcast events afterward (runtime.mbt:564-568)
//       — call gc() TWICE to reach steady state.
//   (5) `gc_role = Root` cells (Effects) are implicit pins. Production
//       canopy creates ZERO push effects in the editor/parser/projection
//       stack (verified by grep 2026-05-23 — only @incr Scope helpers + a
//       tcfx scope in ffi/lambda/lifecycle.mbt:25 use them). Memos are
//       `gc_role = Interior` (memo_data.mbt:46-48) → not implicit roots.
//       Consequence: a shared runtime gc() with NO explicit roots collects
//       EVERY Memo, including the surviving editor's. The probe must
//       observe at least one surviving Memo via `Memo::observe` (observer.mbt:64-79)
//       to attribute the collect to "editor A specifically", not "gc wiped
//       everything Interior."
//
// Three sections:
//   §A — `set_on_change` is a single-occupancy slot (runtime.mbt:449-460);
//        second registrar silently clobbers the first.
//   §B — gc() collects unrooted Memos; surviving editor needs an Observer
//        to root its reactive surface in a shared runtime.
//   §C — A cross-editor Memo reading both parsers' source() — does it
//        survive after one editor is dropped + gc'd, given the cross-Memo
//        is rooted by Observer but its dep is gone?
//
// Decision exit: characterize what discipline editors need to follow to
// coexist on a shared runtime safely, OR conclude that per-editor runtimes
// + bridge signal is the principled near-term path (research report §3
// recommendation update).

///|
let next_probe_source_identity : Ref[Int32] = { val: 0, }

///|
fn json_parser_on(
  rt : @incr.Runtime,
  source : String,
) -> @reactive.ReactiveParser {
  let identity = next_probe_source_identity.val
  next_probe_source_identity.val = identity + 1
  @reactive.ReactiveParser(
    source,
    @_json_lang.json_language,
    source_id=@diagnostic.SourceId(
      "canopy-test:workspace-probe:" + identity.to_string(),
    ),
    runtime=rt,
  )
}

///|
test "P0a gate #1 source identity is construction-scoped and stable" {
  let shared_rt = @incr.Runtime()
  let parser_a = json_parser_on(shared_rt, "[1]")
  let parser_b = json_parser_on(shared_rt, "[1]")
  let source_a = parser_a.source_id()
  inspect(source_a == parser_b.source_id(), content="false")
  parser_a.replace_source("[2]")
  inspect(parser_a.source_id() == source_a, content="true")
}

///|
// ============================================================
// §A — Runtime::set_on_change single-slot contention
//
// Two parsers on a shared runtime; two callbacks registered in order
// (fA, then fB). One revision bump via parser_a.set_source. Observable:
// does fA still fire (multi-listener semantics) or has it been overwritten
// (single-slot semantics)?
//
// Trigger choice: `parser.set_source(new)` discards incremental state and
// publishes one snapshot inside `rt.batch` (parser.mbt:108) — one revision
// bump → on_change fires once. (apply_edit does the same; set_source is
// simpler because no Edit fields are needed.) Per Codex finding, the
// trigger must NOT be nested inside another rt.batch — calling
// set_source from test top-level is correct.
// ============================================================

///|
test "P0a gate #1 §A — set_on_change is single-slot; second registrar clobbers first" {
  let shared_rt = @incr.Runtime()
  let parser_a = json_parser_on(shared_rt, "[1]")
  let parser_b = json_parser_on(shared_rt, "[2]")
  ignore(parser_b)
  let count_a : Ref[Int32] = { val: 0, }
  let count_b : Ref[Int32] = { val: 0, }
  shared_rt.set_on_change(fn() { count_a.val = count_a.val + 1 })
  shared_rt.set_on_change(fn() { count_b.val = count_b.val + 1 })

  // One revision bump.
  parser_a.replace_source("[11]")

  // Verdict: single-slot semantics observed.
  //   fA was overwritten before parser_a's bump → never fired.
  //   fB owns the slot → fired once for the commit.
  inspect(count_a.val, content="0")
  inspect(count_b.val, content="1")
  shared_rt.clear_on_change()
}

///|
/// Sanity control: a single registered callback fires exactly once per
/// revision bump. If §A's count_b were 0, this control would tell us
/// "the slot is wired correctly when uncontended" vs. "on_change is broken
/// against parser.set_source." Keeps §A's verdict attributable.
test "P0a gate #1 §A control — single registered callback fires once per bump" {
  let shared_rt = @incr.Runtime()
  let parser_a = json_parser_on(shared_rt, "[1]")
  let count : Ref[Int32] = { val: 0, }
  shared_rt.set_on_change(fn() { count.val = count.val + 1 })
  parser_a.replace_source("[11]")
  inspect(count.val, content="1")
  shared_rt.clear_on_change()
}

///|
// ============================================================
// §B — gc() collects unrooted Deriveds; watch-rooted Deriveds survive.
//
// Holding a MoonBit parser binding does NOT pin its Runtime-side cells —
// gc_roots are explicit (`add_gc_root`, exposed via `Derived::watch`)
// plus implicit (gc_role = Root cells, i.e. Effects). Production canopy
// creates zero Effects in the editor/parser stack, and Memos are
// `gc_role = Interior` (memo_data.mbt:46-48). So a shared-runtime
// `gc()` with NO explicit roots wipes every Memo, including the
// surviving editor's.
//
// To attribute the collect to "parser A specifically" we root parser
// B's source view through Watch.
//
// Trick — calling rt.gc() requires `phase is Idle`. set_source ran
// inside rt.batch internally; the batch closes before set_source
// returns. So by the time we reach gc(), the runtime is idle. We still
// call gc() TWICE per Codex finding (d): the first call may queue
// broadcast events that the second call drains.
// ============================================================

///|
test "P0a gate #1 §B — gc collects unrooted Deriveds; watch-rooted Deriveds survive" {
  let shared_rt = @incr.Runtime()
  let parser_a = json_parser_on(shared_rt, "[1]")
  let parser_b = json_parser_on(shared_rt, "[2]")

  // Force initial reads so both source views have populated cell data.
  ignore(parser_a.source())
  ignore(parser_b.source())
  let id_a : @incr.CellId = parser_a.source().id()
  let id_b : @incr.CellId = parser_b.source().id()

  // Sanity: both source views exist before gc.
  inspect(shared_rt.cell_info(id_a) is Some(_), content="true")
  inspect(shared_rt.cell_info(id_b) is Some(_), content="true")

  // Root parser B's source view through a Watch; leave parser A
  // unobserved.
  let watch_b = parser_b.source().watch()

  // gc() twice (Codex finding (d) — second call drains any post-mark
  // broadcast queue).
  shared_rt.gc()
  shared_rt.gc()

  // Verdict: parser A's source was collected; parser B's survived.
  inspect(shared_rt.cell_info(id_a) is None, content="true")
  inspect(shared_rt.cell_info(id_b) is Some(_), content="true")
  watch_b.dispose()
}

///|
/// Negative control for §B: with NO observer registered, gc() collects
/// BOTH editors' source views. Distinguishes "gc wiped everything Interior"
/// (expected on a shared runtime with no explicit roots) from "gc only
/// removed parser A" (which would require an attributable explanation
/// the test does not provide).
test "P0a gate #1 §B control — gc with no watches collects ALL Deriveds" {
  let shared_rt = @incr.Runtime()
  let parser_a = json_parser_on(shared_rt, "[1]")
  let parser_b = json_parser_on(shared_rt, "[2]")
  let id_a : @incr.CellId = parser_a.source().id()
  let id_b : @incr.CellId = parser_b.source().id()
  inspect(shared_rt.cell_info(id_a) is Some(_), content="true")
  inspect(shared_rt.cell_info(id_b) is Some(_), content="true")
  shared_rt.gc()
  shared_rt.gc()
  inspect(shared_rt.cell_info(id_a) is None, content="true")
  inspect(shared_rt.cell_info(id_b) is None, content="true")
}

///|
// ============================================================
// §C — Cross-editor Memo: rooted transitively pins both inputs.
//
// A workspace dependency-graph DerivedMap or workspace-scoped Derived that
// reads multiple editors' Memos joins them into one reachability cone:
// rooting the cross-Derived (via Watch or further downstream reachable
// roots) keeps both editors' input Memos alive via gc_dependencies BFS
// (kernel/gc.mbt:63-87). This is the "self-rooting" property workspace
// surfaces would rely on.
//
// Codex recommended `parser.source().get_or_abort().length()` over
// `cached_proj_node` for minimum noise (finding (c)). The cross Derived
// here reads both source().get_or_abort().length()s.
// ============================================================

///|
test "P0a gate #1 §C — rooting a cross-editor Memo transitively pins both inputs" {
  let shared_rt = @incr.Runtime()
  let parser_a = json_parser_on(shared_rt, "[1]")
  let parser_b = json_parser_on(shared_rt, "[2]")
  let id_a : @incr.CellId = parser_a.source().id()
  let id_b : @incr.CellId = parser_b.source().id()
  let cross : @incr.Derived[Int32] = parser_a
    .source()
    .map2(parser_b.source(), (a, b) => a.length() + b.length(), label="cross")
  // Force first computation via read_or_abort (outside-the-graph read) so
  // cross's dependency list is populated before watch/gc.
  let initial : Int32 = cross.read_or_abort()
  inspect(initial, content="6")
  let id_cross : @incr.CellId = cross.id()
  let cross_watch = cross.watch()
  shared_rt.gc()
  shared_rt.gc()
  // cross is rooted → alive.
  inspect(shared_rt.cell_info(id_cross) is Some(_), content="true")
  // Inputs reachable through cross's gc_dependencies → alive.
  inspect(shared_rt.cell_info(id_a) is Some(_), content="true")
  inspect(shared_rt.cell_info(id_b) is Some(_), content="true")
  // Live cross can still be read after gc.
  parser_a.replace_source("[11]")
  inspect(cross.read_or_abort(), content="7")
  cross_watch.dispose()
}

///|
/// Negative control for §C: cross-editor Derived NOT watched → gc collects
/// it AND, since cross was the only thing keeping the source views
/// reachable through gc_dependencies, both source views collected too.
test "P0a gate #1 §C control — unrooted cross-Memo + inputs all collected" {
  let shared_rt = @incr.Runtime()
  let parser_a = json_parser_on(shared_rt, "[1]")
  let parser_b = json_parser_on(shared_rt, "[2]")
  let id_a : @incr.CellId = parser_a.source().id()
  let id_b : @incr.CellId = parser_b.source().id()
  let cross : @incr.Derived[Int32] = @incr.Derived::Derived(shared_rt, fn() {
    parser_a.source().get_or_abort().length() +
    parser_b.source().get_or_abort().length()
  })
  let _ = cross.read_or_abort()
  let id_cross : @incr.CellId = cross.id()
  shared_rt.gc()
  shared_rt.gc()
  inspect(shared_rt.cell_info(id_cross) is None, content="true")
  inspect(shared_rt.cell_info(id_a) is None, content="true")
  inspect(shared_rt.cell_info(id_b) is None, content="true")
}
