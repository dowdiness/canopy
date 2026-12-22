# API Reference

This document provides a high-level reference for the core MoonBit APIs in the `crdt` project.

## SyncEditor (`@editor.SyncEditor`)

The `SyncEditor` is the primary facade for the editor application, coordinating one EGW Editor with the Loom parser and projections.

### Construction
- `new_lambda_editor(agent_id : String, capture_timeout_ms? : Int32 = 500) -> (SyncEditor[@ast.Term], LambdaCompanion) raise`
  Use the Lambda companion package to construct the editor and companion together.

### Text Operations

> All `Int` positions in this section are **UTF-16 code-unit offsets** at the
> editor layer. Cursor-bearing editor APIs maintain a UAX #29 grapheme-cluster
> boundary for local commands with `@moji`. EGW Editor takes the same offsets.
> See [Position Units](#position-units).

- `insert(text : String) -> Unit raise`
  Snaps the current cursor to the previous grapheme boundary, inserts text at
  that position, then snaps the cursor to the next grapheme boundary after the
  inserted text.
- `delete() -> Bool raise Failure`
  Deletes the character at the current cursor position (forward delete).
  Deletes the next UAX #29 grapheme cluster and leaves the cursor on a
  grapheme boundary.
- `backspace() -> Bool raise Failure`
  Deletes the previous UAX #29 grapheme cluster and leaves the cursor on a
  grapheme boundary.
- `move_cursor(position : Int) -> Unit raise Failure`
  Moves the cursor to the specified absolute position. `position` is a
  UTF-16 code-unit offset clamped to the source length, then snapped
  backward to the nearest grapheme boundary.
- `move_cursor_left_grapheme() -> Unit raise Failure`
  Moves left by one grapheme cluster.
- `move_cursor_right_grapheme() -> Unit raise Failure`
  Moves right by one grapheme cluster.
- `move_cursor_left_word() -> Unit raise Failure`
  Moves left to the previous raw UAX #29 word boundary.
- `move_cursor_right_word() -> Unit raise Failure`
  Moves right to the next raw UAX #29 word boundary.
- `get_text() -> String raise Failure`
  Returns the full document text. An unavailable EGW projection raises instead
  of returning stale text or implicitly rebuilding it.
- `get_cursor() -> Int`
  Returns the current cursor position as a UTF-16 code-unit offset. Local movement
  snaps to grapheme boundaries. Remote publication clamps the numeric offset.
- `set_text(new_text : String) -> Unit raise Failure`
  Replaces the entire document text (useful for initialization).
  Plans one grapheme-aligned splice from the two snapshots before submission.

### Undo/Redo
- `insert_and_record(text : String, timestamp_ms : Int) -> Unit raise`
- `delete_and_record(timestamp_ms : Int) -> Bool raise Failure`
- `backspace_and_record(timestamp_ms : Int) -> Bool raise Failure`
- `undo() -> Bool raise Failure`
- `redo() -> Bool raise Failure`
- `can_undo() -> Bool`
- `can_redo() -> Bool`

A command forms one indivisible unit. Timed typing joins eligible commands
inside the capture window. Visible remote and unrecorded writes close the
group. Structural batches and diagnostic fixes are isolated. Undo and Redo
report causal progress even for equal text. An empty or entirely stale group
returns false and produces no export.

### Synchronization
- `export_all() -> @text.SyncMessage raise`
  Exports all operations for initial synchronization.
- `export_since(peer_version : @text.Version) -> @text.SyncMessage raise`
  Exports operations created since the specified peer version.
- `apply_sync(msg : @text.SyncMessage) -> Unit raise`
  Applies a synchronization message received from a peer.
- `get_version() -> @text.Version`
  Returns the current document version.
- `causal_view() -> @history.CausalView`
  Returns a live read-only causal graph view, not a frozen snapshot. Capture
  `children_counts()` once per non-mutating diagnostic refresh; entries count
  direct successors.

EGW 0.13.0 publishes applied UTF-16 changes for edits, history and exact sync.
Admission may commit history before reporting an error. The editor reconciles
available publication before propagating that error; unavailable publication
quarantines the parser/projection mirror while history export remains possible.
Interrupted local edits likewise publish the accepted version before
quarantining an unsettled mirror. Precommit input validation remains a normal
rejection. `MarkdownEditor::portable_markdown()` also raises `Failure` when its
canonical source cannot be read.
Structural batches validate all ranges on one source before any write.
Use `apply_span_edits_with_trace` with the original version to receive
verified, grapheme-resolved spans in planner order.

### AST & Parsing
- `parser_ast() -> @incr.Derived[T] raise Failure`
  Returns the current reactive AST handle.
- `get_errors() -> Array[String] raise Failure`
  Returns formatted parse errors.
- `is_parse_valid() -> Bool raise Failure`
  Returns true if the current text parses without errors.

### Projectional Editing
- `delete_node(node_id : @core.NodeId, timestamp_ms : Int) -> Result[Unit, TreeEditError] raise`
  Deletes a node by round-tripping through the text CRDT.
- `commit_edit(node_id : @core.NodeId, new_text : String, timestamp_ms : Int) -> Result[Unit, TreeEditError] raise`
  Commits an inline text edit on a node.
- `move_node(source_id : @core.NodeId, target_id : @core.NodeId, position : @core.DropPosition, timestamp_ms : Int) -> Result[Array[@core.SpanEdit], TreeEditError] raise`
  Moves a node via drag-and-drop. On success, returns the `SpanEdit`s applied
  to the underlying text CRDT so callers can record a patch-level trace
  alongside the originating intent.

### WebSocket / Wire Protocol
- `decode_message(data : Bytes) -> SyncMessage?`
  Compatibility decoder that drops malformed frames by returning `None`.
- `decode_message_result(data : Bytes) -> Result[SyncMessage, ProtocolError]`
  Typed decoder that returns explicit protocol failure reasons as data.
- `ws_on_message(data : Bytes) -> Unit`
  Applies incoming wire data. Malformed protocol/input frames are intentionally
  dropped as resilience policy; typed decode helpers exist when diagnostics are
  needed outside the hot path.

## Bulk text input

Use `SyncEditor::set_text` to supply a complete snapshot or
`SyncEditor::set_text_with_change` to receive the splice and acceptance flag.
The public `compute_edit` helper was removed because comparing snapshots
cannot establish where a replicated edit landed.

The public `SyncEditor::mark_dirty` reset was also removed. Both removals
are explicit breaking exceptions to the Tier 1 deprecation rule. A manual
reset would discard incremental replay evidence. Use command or admission
APIs to update the mirror. Only a remote `SnapshotRequired` triggers a seed.
After quarantine, export retained history and admit it into a fresh host.

## Position Units

> **Status (2026-05-13):** `moji` shipped in canopy [#251][canopy251] and
> the editor layer now keeps cursor and local splice endpoints on UAX #29
> grapheme boundaries. The public unit remains a UTF-16 code-unit offset,
> not a grapheme ordinal.

[canopy251]: https://github.com/dowdiness/canopy/pull/251

The main position units are:

| Layer | Unit (today) | What it counts |
|---|---|---|
| Projection spans (`ProjNode.start` / `.end`, `SourceMap`, token spans, `@loomcore.Range`) | UTF-16 code-unit source offsets, half-open `[start, end)` | Source/CST positions from parser and projection code. These are not eg-walker item-space positions and not ProseMirror tree positions. |
| Editor cursor and splice APIs (`SyncEditor::*`) | UTF-16 code-unit offset, snapped to a UAX #29 grapheme boundary | Non-BMP code points still occupy 2 code units; combining marks occupy 1 code unit but are not exposed as cursor stops inside a cluster. |
| Bulk text input (`SyncEditor::set_text_with_change`) | UTF-16 code-unit offsets aligned to grapheme boundaries | The minimal splice fields still use code-unit lengths, but prefix/suffix comparison walks full grapheme clusters. |
| Protocol source spans (`ViewNode.text_range`, `TokenSpan`, `ViewPatch.TextChange`, `Decoration`, `Diagnostic`, `TextEdit`, `SetDocCursor`) | UTF-16 document code-unit offsets | JSON numbers at the wire boundary. See `protocol/README.md` for the field-by-field contract. |
| ProseMirror cursor intent (`SetPmCursor.pm_tree_position`) | ProseMirror tree position | Position in the PM document tree. Convert before calling source-text APIs. |
| EGW `@text.Editor` | UTF-16 code-unit offset | EGW resolves scalar boundaries and item identity internally. The independent CLI editor uses the lower-level item-space API. |

No `GraphemeOffset` opaque type exists today. Keep treating public editor
positions as UTF-16 code-unit offsets that are expected to lie on grapheme
boundaries.

### Non-ASCII Status

The local editor text paths are grapheme-aware after [#251][canopy251] and
the follow-up parser/undo fixes for #216:

| Inputs | Status |
|---|---|
| BMP combining marks (NFD `"e\u{0301}"`) | **Fixed at the editor layer.** Cursor movement, `backspace`, local splice snapping, and text diff operate on the full grapheme cluster. |
| Surrogate-pair inputs (emoji, ZWJ family, regional indicator) through `SyncEditor` | **Fixed for local mutation and parser-recovery paths.** `editor/sync_editor_text_wbtest.mbt` covers non-BMP insert, `set_text`, RI re-pairing, and ZWJ cluster fusion. |

Callers should still treat public editor positions as UTF-16 code-unit offsets
and prefer editor APIs that snap or validate grapheme boundaries instead of
constructing offsets arithmetically across non-ASCII text.

## EphemeralStore (`@editor.EphemeralStore`)

Manages transient state like peer cursors and presence information.

- `set(key : String, value : EphemeralValue) -> Unit raise EphemeralError`
  Sets a value for a specific key (usually a peer ID).
- `get(key : String) -> EphemeralValue?`
  Retrieves a value for a key.
- `delete(key : String) -> Unit raise EphemeralError`
  Removes a key from the store.
- `encode_all() -> Bytes`
  Encodes all non-expired state for broadcasting.
- `apply(data : Bytes) -> Unit raise EphemeralError`
  Applies an encoded update from a peer.
- `remove_outdated() -> Unit`
  Prunes expired entries based on `timeout_ms`.

## Editor Error Types

The `editor` package now uses typed boundary errors rather than raw strings for
its main internal error surfaces:

- `EphemeralError`
- `TreeEditError`
- `ProtocolError`

Each exposes `.message()` for conversion at UI/FFI edges.

Low-level sync/document failures still come from `@text.TextError` and should
remain owned by the text layer.

## JavaScript FFI Edge

The root JS FFI remains a string/JSON boundary. Internal typed errors are
flattened there rather than earlier in the call stack.

Examples:

- `apply_tree_edit_json(handle, op_json, timestamp_ms) -> "ok" | "error: ..."`
- `apply_sync_json(handle, sync_json) -> String`
- `export_all_json(handle) -> String`

See [JS Integration](JS_INTEGRATION.md) for the browser-facing surface.
