// Parser-facing SyncEditor methods.

///|
/// Flag that the projection registry / source map / proj node may be stale.
/// All text-changing paths (insert, backspace, apply_text_edit_internal,
/// undo/redo via mark_dirty, remote sync) converge here after the parser
/// has been updated — the Parser itself batches its own signal updates
/// internally via Runtime::batch.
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
  self.document_version.set(version)
}

///|
/// Store `failure` as the reason this projection is unsafe and return it.
fn[T] ProjectionState::record_parser_failure(
  self : ProjectionState[T],
  failure : Failure,
) -> Failure {
  self.parser_failure = Some(failure)
  failure
}

///|
/// Parse one committed transition. `changes` must rebuild `new_source` from
/// the parser-held source; a change set that does not is a mirror divergence
/// and quarantines the projection instead of parsing a different text.
fn[T] ProjectionState::apply_parser_changes(
  self : ProjectionState[T],
  changes : @text_change.ChangeSet,
  new_source : String,
) -> Unit raise Failure {
  let parser_source = self.parser.current_snapshot().source
  match (Some(changes.apply(parser_source)) catch { _ => None }) {
    Some(rebuilt) if rebuilt != new_source =>
      raise self.record_parser_failure(
        Failure("parser change set does not rebuild the committed source"),
      )
    _ => ()
  }
  try {
    match self.publish_changes {
      Some(publish) => publish(self.parser, changes)
      None => self.parser.apply_changes(changes)
    }
  } catch {
    @loom.SourceMismatch =>
      raise self.record_parser_failure(
        Failure("parser source diverged from the committed source"),
      )
  }
}

///|
/// The change set of one splice against `old_source`; `None` means the splice
/// is computed from the two texts.
fn[T] ProjectionState::single_edit_changes(
  self : ProjectionState[T],
  old_source : String,
  new_source : String,
  known_edit : @text_change.Edit?,
) -> @text_change.ChangeSet raise Failure {
  let edit = match known_edit {
    Some(edit) => edit
    None => compute_edit(old_source, new_source)
  }
  @text_change.ChangeSet::replace(
    old_length=old_source.length(),
    start=edit.start,
    end=edit.end,
    text=edit.text,
  ) catch {
    error =>
      raise self.record_parser_failure(
        Failure(
          "applied edit is not a change of the committed source: \{error}",
        ),
      )
  }
}

///|
fn[T] SyncEditor::sync_parser_after_text_change(
  self : SyncEditor[T],
  old_source : String,
  new_source : String,
  known_edit : @text_change.Edit?,
) -> Unit raise Failure {
  self.projection.ensure_parser_healthy()
  editor_perf_measure("documentVersionUpdate", () => {
    self.projection.set_document_version(self.authority.doc.version())
  })
  // Equal texts skip the parse; projection mirrors still observe the causal
  // document-version advance.
  guard old_source != new_source else {
    self.observe_parser_synchronized()
    return
  }
  editor_perf_measure("parserApply", () => {
    let changes = self.projection.single_edit_changes(
      old_source, new_source, known_edit,
    )
    self.projection.apply_parser_changes(changes, new_source)
  })
  self.projection.mark_projection_dirty()
  self.observe_parser_synchronized()
}

///|
/// Parse a committed transition that carries several hunks as one change set,
/// so the batch costs one parse.
fn[T] SyncEditor::sync_parser_from_changes(
  self : SyncEditor[T],
  changes : @text_change.ChangeSet,
  new_source : String,
) -> Unit raise Failure {
  self.projection.ensure_parser_healthy()
  editor_perf_measure("documentVersionUpdate", () => {
    self.projection.set_document_version(self.authority.doc.version())
  })
  editor_perf_measure("parserApplyChanges", () => {
    self.projection.apply_parser_changes(changes, new_source)
  })
  self.projection.mark_projection_dirty()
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
) -> Unit raise Failure {
  self.projection.ensure_parser_healthy()
  editor_perf_measure("documentVersionUpdate", () => {
    self.projection.set_document_version(self.authority.doc.version())
  })
  editor_perf_measure("parserSeed", () => {
    self.projection.set_parser_source(seed)
  })
  self.projection.mark_projection_dirty()
  self.observe_parser_synchronized()
}

///|
fn[T] SyncEditor::sync_parser_from_coherent_seed(
  self : SyncEditor[T],
) -> Unit raise Failure {
  let seed = self.authority.get_text()
  self.sync_parser_from_supplied_seed(seed)
}

///|
/// Shift peer cursors across one local transition. `known_edit` is the splice
/// that produced it; without one, the sequential diff of the two texts is used.
fn[T] SyncEditor::adjust_peer_cursors_after_text_change(
  self : SyncEditor[T],
  old_source : String,
  new_source : String,
  known_edit : @text_change.Edit?,
) -> Unit {
  if old_source == new_source {
    return
  }
  match known_edit {
    Some(edit) => self.interaction.adjust_cursor_view_for_edit(edit)
    None =>
      for edit in merge_to_edits(old_source, new_source) {
        self.interaction.adjust_cursor_view_for_edit(edit)
      }
  }
}

///|
/// Return true only for ASCII text without a CRLF grapheme. The local state is
/// limited to the previous code unit so the ASCII and CRLF checks share one
/// source pass; non-ASCII and CRLF transitions remain on the canonical diff.
fn is_ascii_without_crlf(text : String) -> Bool {
  let mut previous_was_cr = false
  for ch in text {
    if !ch.is_ascii() || (previous_was_cr && ch == '\n') {
      return false
    }
    previous_was_cr = ch == '\r'
  }
  true
}

///|
/// A known edit is safe to reuse when it describes the same minimal UTF-16
/// range as the source transition. Prefix/suffix equality proves the changed
/// window is in the right place; the edge checks conservatively reject ranges
/// that could be shrunk or shifted across repeated code units. Matching edge
/// characters intentionally reduce the fast-path hit rate and use the
/// canonical grapheme-aware diff instead of weakening this proof.
fn known_edit_matches_source_change(
  old_source : String,
  new_source : String,
  edit : @text_change.Edit,
) -> Bool {
  let start = edit.start
  let old_len = edit.deleted_length()
  let new_len = edit.text.length()
  if start < 0 ||
    old_len < 0 ||
    new_len < 0 ||
    start > old_source.length() ||
    start > new_source.length() ||
    old_len > old_source.length() - start ||
    new_len > new_source.length() - start {
    return false
  }
  // The hint now carries its inserted text; it must be the text that landed.
  if new_source[start:start + new_len] != edit.text[:] {
    return false
  }
  if !is_ascii_without_crlf(old_source) || !is_ascii_without_crlf(new_source) {
    return false
  }
  let old_end = start + old_len
  let new_end = start + new_len
  if old_len == 0 && new_len == 0 && start != old_source.length() {
    return false
  }
  if old_source[:start] != new_source[:start] ||
    old_source[old_end:] != new_source[new_end:] {
    return false
  }
  if old_len == 0 {
    if new_len > 0 &&
      start < old_source.length() &&
      new_source.at(start) == old_source.at(start) {
      return false
    }
    if new_len > 0 &&
      start > 0 &&
      new_source.at(new_end - 1) == old_source.at(start - 1) {
      return false
    }
  } else if new_len == 0 {
    if old_end < old_source.length() &&
      old_source.at(start) == old_source.at(old_end) {
      return false
    }
    if start > 0 && old_source.at(old_end - 1) == old_source.at(start - 1) {
      return false
    }
  } else if old_source.at(start) == new_source.at(start) ||
    old_source.at(old_end - 1) == new_source.at(new_end - 1) {
    return false
  }
  true
}

///|
/// The CRDT may place inserts at different positions than the cursor indicates
/// (e.g. after set_text, position semantics can diverge). Verify the known edit
/// against the actual text change so cursor adjustments use the real positions.
fn resolve_applied_edit(
  old_source : String,
  new_source : String,
  known_edit : @text_change.Edit?,
) -> @text_change.Edit? raise Failure {
  match known_edit {
    None => None
    Some(edit) =>
      if known_edit_matches_source_change(old_source, new_source, edit) {
        Some(edit)
      } else {
        let actual = editor_perf_measure("resolveAppliedEditDiff", () => {
          compute_edit(old_source, new_source)
        })
        Some(actual)
      }
  }
}

///|
/// The base-coordinate change set of `edits`, which are sequential: each one
/// addresses the text produced by the edits before it.
fn sequential_change_set(
  old_length : Int32,
  edits : ArrayView[@text_change.Edit],
) -> @text_change.ChangeSet raise @text_change.ChangeError {
  let mut changes = @text_change.ChangeSet::empty(old_length)
  for edit in edits {
    changes = changes.compose(
      @text_change.ChangeSet::replace(
        old_length=changes.new_length,
        start=edit.start,
        end=edit.end,
        text=edit.text,
      ),
    )
  }
  changes
}

///|
/// Settle an exact peer publication: shift peer cursors across its hunks and
/// parse it once. Equal texts skip the parse.
fn[T] SyncEditor::settle_exact_text_admission(
  self : SyncEditor[T],
  parser_source : String,
  changes : @text_change.ChangeSet,
  after_version : @text.Version,
  authority_advanced : Bool,
) -> Unit raise Failure {
  if authority_advanced {
    self.observe_committed_transition_settled()
  }
  let new_source = changes.apply(parser_source) catch {
    error =>
      raise self.projection.record_parser_failure(
        Failure(
          "peer publication does not apply to the parser source: \{error}",
        ),
      )
  }
  if new_source == parser_source {
    if authority_advanced {
      self.projection.set_document_version(after_version)
      self.observe_parser_synchronized()
    }
    return
  }
  self.interaction.clamp_cursor_to_length(new_source.length())
  self.interaction.adjust_cursor_view_for_changes(changes)
  self.taint_pending_transforms()
  self.sync_parser_from_changes(changes, new_source)
}

///|
#derive(Eq, Debug)
priv enum ProjectionContinuation {
  /// Parse the committed splice.
  ReplayEdit(@text_change.Edit)
  /// Parse the committed hunks as one change set.
  ReplayChanges(@text_change.ChangeSet)
  SourceUnchanged
  NeedsSeed
}

///|
fn classify_projection_continuation(
  old_source : String,
  new_source : String,
  replay_edit : @text_change.Edit?,
) -> ProjectionContinuation {
  if old_source == new_source {
    ProjectionContinuation::SourceUnchanged
  } else {
    match replay_edit {
      Some(edit) => ProjectionContinuation::ReplayEdit(edit)
      None => ProjectionContinuation::NeedsSeed
    }
  }
}

///|
#derive(Eq, Debug)
#warnings("-unused_value")
priv suberror CommittedTransitionRejection {
  NoCausalAdvance
}

///|
#derive(Eq, Debug)
#warnings("-unused_value")
priv struct CommittedTransition {
  before_version : @text.Version
  after_version : @text.Version
  continuation : ProjectionContinuation
}

///|
fn CommittedTransition::CommittedTransition(
  before_version~ : @text.Version,
  after_version~ : @text.Version,
  continuation~ : ProjectionContinuation,
) -> CommittedTransition raise CommittedTransitionRejection {
  guard before_version != after_version else {
    raise CommittedTransitionRejection::NoCausalAdvance
  }
  { before_version, after_version, continuation, }
}

///|
fn[T] SyncEditor::interpret_committed_transition(
  self : SyncEditor[T],
  old_source : String,
  new_source : String,
  transition : CommittedTransition,
  interaction_edit : @text_change.Edit?,
) -> Unit raise Failure {
  editor_perf_measure("peerCursorAdjust", () => {
    match (interaction_edit, transition.continuation) {
      (None, ReplayChanges(changes)) =>
        self.interaction.adjust_cursor_view_for_changes(changes)
      _ =>
        self.adjust_peer_cursors_after_text_change(
          old_source, new_source, interaction_edit,
        )
    }
  })
  editor_perf_measure("parserSync", () => {
    match transition.continuation {
      ReplayEdit(edit) =>
        self.sync_parser_after_text_change(old_source, new_source, Some(edit))
      ReplayChanges(changes) =>
        self.sync_parser_from_changes(changes, new_source)
      SourceUnchanged =>
        self.sync_parser_after_text_change(old_source, new_source, None)
      NeedsSeed => self.sync_parser_from_coherent_seed()
    }
  })
}

///|
fn[T] SyncEditor::settle_committed_text_change(
  self : SyncEditor[T],
  old_source : String,
  new_source : String,
  before_version : @text.Version,
  continuation : ProjectionContinuation,
  interaction_edit : @text_change.Edit?,
) -> Unit raise Failure {
  let transition = editor_perf_measure("committedTransition", () => {
    try! CommittedTransition(
      before_version~,
      after_version=self.authority.doc.version(),
      continuation~,
    )
  })
  self.observe_committed_transition_settled()
  self.interpret_committed_transition(
    old_source, new_source, transition, interaction_edit,
  )
}

///|
fn[T] SyncEditor::apply_local_text_change(
  self : SyncEditor[T],
  old_source : String,
  new_source : String,
  known_edit : @text_change.Edit?,
  before_version? : @text.Version,
) -> Unit raise Failure {
  let applied_edit = resolve_applied_edit(old_source, new_source, known_edit)
  match before_version {
    Some(before_version) => {
      let after_version = self.authority.doc.version()
      if after_version == before_version {
        editor_perf_measure("peerCursorAdjust", () => {
          self.adjust_peer_cursors_after_text_change(
            old_source, new_source, applied_edit,
          )
        })
        editor_perf_measure("parserSync", () => {
          self.sync_parser_after_text_change(
            old_source, new_source, applied_edit,
          )
        })
      } else {
        let continuation = classify_projection_continuation(
          old_source, new_source, applied_edit,
        )
        self.settle_committed_text_change(
          old_source, new_source, before_version, continuation, applied_edit,
        )
      }
    }
    None => {
      editor_perf_measure("peerCursorAdjust", () => {
        self.adjust_peer_cursors_after_text_change(
          old_source, new_source, applied_edit,
        )
      })
      editor_perf_measure("parserSync", () => {
        self.sync_parser_after_text_change(old_source, new_source, applied_edit)
      })
    }
  }
}

///|
/// Settle a batch of local splices. `applied` lists them in application
/// order, each against the text the previous ones produced: peer cursors
/// follow every step, and the parser sees the batch as one change set.
fn[T] SyncEditor::settle_committed_span_change(
  self : SyncEditor[T],
  old_source : String,
  new_source : String,
  before_version : @text.Version,
  applied : Array[@text_change.Edit],
) -> Unit raise Failure {
  let continuation = if old_source == new_source {
    ProjectionContinuation::SourceUnchanged
  } else {
    let changes = sequential_change_set(old_source.length(), applied) catch {
      error =>
        raise self.projection.record_parser_failure(
          Failure("applied span edits do not form a change set: \{error}"),
        )
    }
    ProjectionContinuation::ReplayChanges(changes)
  }
  let transition = editor_perf_measure("committedTransition", () => {
    try! CommittedTransition(
      before_version~,
      after_version=self.authority.doc.version(),
      continuation~,
    )
  })
  self.observe_committed_transition_settled()
  editor_perf_measure("peerCursorAdjust", () => {
    for edit in applied {
      self.interaction.adjust_cursor_view_for_edit(edit)
    }
  })
  editor_perf_measure("parserSync", () => {
    match transition.continuation {
      SourceUnchanged =>
        self.sync_parser_after_text_change(old_source, new_source, None)
      ReplayChanges(changes) =>
        self.sync_parser_from_changes(changes, new_source)
      ReplayEdit(_) | NeedsSeed => abort("invalid multi-span continuation")
    }
  })
}

///|
pub fn[T] SyncEditor::mark_dirty(self : SyncEditor[T]) -> Unit raise Failure {
  self.projection.ensure_parser_healthy()
  self.projection.set_document_version(self.authority.doc.version())
  self.projection.set_parser_source(self.authority.get_text())
  self.projection.mark_projection_dirty()
}

///|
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

///|
/// Sequential edits turning `old_text` into `new_text`, empty when the texts
/// are equal. Disjoint regions stay separate so peer cursors outside them keep
/// their place when no exact splice is known.
fn merge_to_edits(
  old_text : String,
  new_text : String,
) -> Array[@text_change.Edit] {
  compute_text_edits(old_text, new_text)
}
