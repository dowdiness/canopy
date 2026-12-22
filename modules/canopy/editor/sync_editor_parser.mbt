// Parser-facing SyncEditor methods.

///|
/// Flag that the projection registry / source map / proj node may be stale.
fn[T] ProjectionState::mark_projection_dirty(self : ProjectionState[T]) -> Unit {
  self.projection_dirty = true
}

///|
/// Reject parser and projection work after Loom has raised Failure. The stored
/// value is re-raised unchanged so callers can quarantine the owning editor.
fn[T] ProjectionState::ensure_parser_healthy(
  self : ProjectionState[T],
) -> Unit raise Failure {
  match self.parser_failure {
    Some(failure) => raise failure
    None => ()
  }
}

///|
fn[T] SyncEditor::ensure_parser_healthy(
  self : SyncEditor[T],
) -> Unit raise Failure {
  self.projection.ensure_parser_healthy()
}

///|
/// Whether parser-derived operations are safe on this editor. A parser-only
/// failure leaves CRDT access available; authority text reads can also fail.
fn[T] ProjectionState::is_parser_healthy(self : ProjectionState[T]) -> Bool {
  self.parser_failure is None
}

///|
pub fn[T] SyncEditor::is_parser_healthy(self : SyncEditor[T]) -> Bool {
  self.projection.is_parser_healthy()
}

///|
fn[T] ProjectionState::set_document_version(
  self : ProjectionState[T],
  version : @text.Version,
) -> Unit {
  self.settled_version = version
  self.document_version.set(version)
}

///|
fn[T] ProjectionState::publish_document_version(
  self : ProjectionState[T],
  after_version : @text.Version,
) -> Unit raise Failure {
  self.ensure_parser_healthy()
  editor_perf_measure("documentVersionUpdate", () => {
    self.set_document_version(after_version)
  })
}

///|
/// EGW and Loom's live parser advance immediately. A host batch can only
/// roll back the reactive inputs, so the mirror becomes unsafe on rollback.
/// The derived snapshot has its own key, distinct from both input undo keys.
fn[T] SyncEditor::finish_parser_publication(self : SyncEditor[T]) -> Unit {
  let parser = self.projection.parser
  self.projection.settled_parser_revision = parser.current_snapshot().revision
  parser
  .runtime()
  .record_batch_rollback(parser.snapshot().id(), () => {
    if self.projection.parser_failure is None {
      self.authority.last_recorded = None
      self.projection.parser_failure = Some(
        Failure("editor publication rolled back after authority acceptance"),
      )
    }
  })
  self.observe_parser_synchronized()
}

///|
fn[T] ProjectionState::set_parser_source(
  self : ProjectionState[T],
  source : String,
) -> Unit {
  self.parser.replace_source(source)
}

///|
fn[T] SyncEditor::sync_parser_from_supplied_seed(
  self : SyncEditor[T],
  seed : String,
  after_version : @text.Version,
) -> Unit raise Failure {
  self.projection.publish_document_version(after_version)
  editor_perf_measure("parserSeed", () => {
    self.projection.set_parser_source(seed)
  })
  self.projection.mark_projection_dirty()
  self.finish_parser_publication()
}

///|
/// Shift peer cursors across a transition whose change is unknown, using the
/// sequential diff of the two texts so cursors outside the changed regions
/// keep their place.
fn[T] SyncEditor::adjust_peer_cursors_after_text_change(
  self : SyncEditor[T],
  old_source : String,
  new_source : String,
) -> Unit {
  for edit in @snapshot_text.peer_edits(old_source, new_source) {
    self.interaction.adjust_cursor_view_for_edit(edit)
  }
}

///|
priv enum CursorIntent {
  Preserve
  EditEnd(Int32)
  ForwardDelete(Int32)
  Focus(Int32)
}

///|
priv enum HintIntent {
  Taint
  Structural(@core.IdentityTransform?)
}

///|
fn InteractionState::place_cursor(
  self : InteractionState,
  intent : CursorIntent,
  changes : @text_change.ChangeSet,
  source : String,
) -> Unit {
  let offset = match intent {
    Focus(position) => {
      self.set_cursor_prev_grapheme_boundary(
        source,
        clamp_utf16_offset(source, position),
      )
      return
    }
    Preserve => self.cursor
    // An acceptance observer may have explicitly repositioned the caret.
    ForwardDelete(previous) if previous != self.cursor => self.cursor
    ForwardDelete(previous) | EditEnd(previous) => {
      let mut end = previous
      let mut shift = 0
      for edit in changes.iter() {
        end = edit.start + shift + edit.text.length()
        shift += edit.text.length() - edit.deleted_length()
      }
      end
    }
  }
  self.set_cursor_next_grapheme_boundary(
    source,
    clamp_utf16_offset(source, offset),
  )
}

///|
/// Settlement checks report a parser that no longer mirrors committed text.
const PARSER_DIVERGED : String = "parser source diverged from the committed source"

///|
priv enum ProjectionContinuation {
  SourceUnchanged
  Replay(@text_change.ChangeSet)
}

///|
/// A local publication has an independent authority snapshot. Remote Exact
/// instead carries all the evidence needed to advance the held parser base.
fn projection_continuation(
  changes : @text_change.ChangeSet,
  base~ : String,
  expected? : String,
  advanced~ : Bool,
) -> (String, ProjectionContinuation) raise Failure {
  let result = changes.apply(base) catch {
    error => fail("publication does not apply to the parser source: \{error}")
  }
  if expected is Some(text) && result != text {
    fail(PARSER_DIVERGED)
  }
  if result == base {
    return (result, SourceUnchanged)
  }
  guard advanced else { fail("visible change without a causal advance") }
  (result, Replay(changes))
}

///|
fn[T] ProjectionState::verify_parser_base(
  self : ProjectionState[T],
  source : String,
) -> Unit raise Failure {
  self.ensure_parser_healthy()
  let live = self.parser.current_snapshot()
  guard live.revision == self.settled_parser_revision && live.source == source else {
    fail(PARSER_DIVERGED)
  }
}

///|
fn[T] ProjectionState::apply_parser_changes(
  self : ProjectionState[T],
  changes : @text_change.ChangeSet,
  base~ : String,
  expected~ : String,
) -> Unit raise Failure {
  self.verify_parser_base(base)
  self.parser.apply_changes(changes) catch {
    @loom.SourceMismatch => fail(PARSER_DIVERGED)
  }
  guard self.parser.current_snapshot().source == expected else {
    fail(PARSER_DIVERGED)
  }
}

///|
/// One edge per publication. The editor identity and parser snapshots bound
/// this edge even when a causal advance leaves the parser revision unchanged.
fn[T] SyncEditor::settle_exact(
  self : SyncEditor[T],
  origin : @text.UpdateOrigin,
  changes : @text_change.ChangeSet,
  cursor : CursorIntent,
  hint : HintIntent,
  before~ : @text.Version,
  after~ : @text.Version,
  base~ : String,
  expected? : String,
) -> Unit raise Failure {
  let advanced = before != after
  guard before == self.projection.settled_version &&
    after == self.authority.session.version() &&
    after == self.authority.session.history_version() else {
    fail("discontinuous editor publication")
  }
  let (result, continuation) = projection_continuation(
    changes,
    base~,
    expected?,
    advanced~,
  )
  // Local commands place the caret before settlement so an observer can
  // reposition it. Remote clamping belongs to mirror synchronization.
  match origin {
    Remote => ()
    Undo | Redo if !advanced => ()
    _ => self.interaction.place_cursor(cursor, changes, result)
  }
  if advanced {
    self.observe_committed_transition_settled()
  }
  self.projection.verify_parser_base(base)
  if origin is Remote {
    self.interaction.clamp_cursor_to_length(result.length())
  }
  if !advanced {
    return
  }
  if continuation is Replay(delta) {
    editor_perf_measure("peerCursorAdjust", () => {
      self.interaction.adjust_cursor_view_for_changes(delta)
    })
    match hint {
      Taint => self.taint_pending_transforms()
      Structural(Some(transform)) =>
        self.projection.push_identity_hint(transform)
      Structural(None) => ()
    }
  }
  editor_perf_measure("parserSync", () => {
    self.projection.publish_document_version(after)
    // The version write can run listeners after the settlement check.
    match continuation {
      SourceUnchanged => self.projection.verify_parser_base(base)
      Replay(delta) => {
        editor_perf_measure("parserApply", () => {
          self.projection.apply_parser_changes(delta, base~, expected=result)
        })
        self.projection.mark_projection_dirty()
      }
    }
  })
  self.finish_parser_publication()
}

///|
/// Invalidated may have accepted history without publishing a readable view.
/// A plain rejection never mutates capture, hints, cursors or the projection.
fn[T] SyncEditor::settle_applied_update(
  self : SyncEditor[T],
  base : @text.TextSnapshot,
  outcome : @text.Edit,
  cursor : CursorIntent,
  hint : HintIntent,
  capture : Capture,
) -> @text.TextUpdate? raise Failure {
  let update = match outcome {
    Rejected(InvalidChange(_) | StaleVersion) => return None
    Rejected(error) => raise Failure((error : Error).to_string())
    Invalidated(error) => raise self.quarantine_projection_failure(error)
    Applied(update) => update
  }
  if update.before != update.after {
    self.observe_authority_acceptance()
    self.authority.last_recorded = match capture {
      Typing(time) if self.authority.tracking => Some(time)
      _ => None
    }
  }
  try {
    let snapshot = editor_perf_measure("applyEditNewSnapshot", () => {
      self.authority.snapshot()
    })
    guard base.version == update.before && snapshot.version == update.after else {
      fail("editor snapshot version mismatch")
    }
    editor_perf_measure("localTextChange", () => {
      self.settle_exact(
        update.origin,
        update.change_set(),
        cursor,
        hint,
        before=update.before,
        after=update.after,
        base=base.text,
        expected=snapshot.text,
      )
    })
  } catch {
    error => raise self.quarantine_projection_failure(error)
  }
  Some(update)
}

///|
/// Read parse diagnostics from the synchronized mirror.
pub fn[T] SyncEditor::get_errors(
  self : SyncEditor[T],
) -> Array[String] raise Failure {
  self.projection.ensure_parser_healthy()
  if self.authority.get_text() == "" {
    return []
  }
  self.projection.formatted_parser_diagnostics()
}

///|
pub fn[T] SyncEditor::is_parse_valid(
  self : SyncEditor[T],
) -> Bool raise Failure {
  self.get_errors().is_empty()
}

///|
fn[T] ProjectionState::parser_runtime(
  self : ProjectionState[T],
) -> @incr.Runtime raise Failure {
  self.ensure_parser_healthy()
  self.parser.runtime()
}

///|
fn[T] ProjectionState::parser_source_id(
  self : ProjectionState[T],
) -> @diagnostic.SourceId {
  self.parser.source_id()
}

///|
fn[T] ProjectionState::parser_snapshot(
  self : ProjectionState[T],
) -> @incr.Derived[@loom.ParseSnapshot] raise Failure {
  self.ensure_parser_healthy()
  self.parser.snapshot()
}

///|
fn[T] ProjectionState::parser_syntax_tree(
  self : ProjectionState[T],
) -> @incr.Derived[@seam.SyntaxNode] raise Failure {
  self.ensure_parser_healthy()
  self.parser.syntax_tree()
}

///|
fn[T] ProjectionState::parser_ast(
  self : ProjectionState[T],
) -> @incr.Derived[T] raise Failure {
  self.ensure_parser_healthy()
  self.ast
}

///|
fn[T] ProjectionState::parser_source(
  self : ProjectionState[T],
) -> @incr.Derived[String] raise Failure {
  self.ensure_parser_healthy()
  self.parser.source()
}

///|
fn[T] ProjectionState::parser_diagnostics(
  self : ProjectionState[T],
) -> @incr.Derived[@loom.DiagnosticSet] raise Failure {
  self.ensure_parser_healthy()
  self.parser.diagnostics()
}

///|
fn[T] ProjectionState::formatted_parser_diagnostics(
  self : ProjectionState[T],
) -> Array[String] {
  self.parser.diagnostics().read_or_abort().format()
}

///|
/// The reactive runtime owned by the parser. Exposed so downstream
/// consumers (e.g. the FFI typecheck bundle) can join the same graph
/// and react to edits without a second parse of the editor's text.
pub fn[T] SyncEditor::parser_runtime(
  self : SyncEditor[T],
) -> @incr.Runtime raise Failure {
  self.projection.parser_runtime()
}

///|
/// Stable source identity owned by this editor's parser.
pub fn[T] SyncEditor::parser_source_id(
  self : SyncEditor[T],
) -> @diagnostic.SourceId {
  self.projection.parser_source_id()
}

///|
/// Reactive view of the parser's complete coherent snapshot.
pub fn[T] SyncEditor::parser_snapshot(
  self : SyncEditor[T],
) -> @incr.Derived[@loom.ParseSnapshot] raise Failure {
  self.projection.parser_snapshot()
}

///|
/// Reactive view of the parser's recovered CST. Tracked when `.get_or_abort()`
/// inside a memo closure.
pub fn[T] SyncEditor::parser_syntax_tree(
  self : SyncEditor[T],
) -> @incr.Derived[@seam.SyntaxNode] raise Failure {
  self.projection.parser_syntax_tree()
}

///|
/// Reactive view of the parser's recovered AST. Tracked when read via
/// `.get_or_abort()` inside a memo closure.
pub fn[T] SyncEditor::parser_ast(
  self : SyncEditor[T],
) -> @incr.Derived[T] raise Failure {
  self.projection.parser_ast()
}

///|
/// Reactive view of the parser's source text.
pub fn[T] SyncEditor::parser_source(
  self : SyncEditor[T],
) -> @incr.Derived[String] raise Failure {
  self.projection.parser_source()
}

///|
/// Reactive view of the parser's diagnostic set.
pub fn[T] SyncEditor::parser_diagnostics(
  self : SyncEditor[T],
) -> @incr.Derived[@loom.DiagnosticSet] raise Failure {
  self.projection.parser_diagnostics()
}
