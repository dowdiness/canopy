// Text and cursor operations for SyncEditor.

///|
priv enum SplicePolicy {
  SnapToGrapheme
  ExactBoundaries
}

///|
fn clamp_utf16_offset(text : String, position : Int32) -> Int32 {
  if position < 0 {
    0
  } else if position > text.length() {
    text.length()
  } else {
    position
  }
}

///|
fn utf16_offset_to_item_pos(text : String, offset : Int32) -> Int32 {
  let target = clamp_utf16_offset(text, offset)
  let mut utf16_pos = 0
  let mut item_pos = 0
  for ch in text {
    let next_utf16_pos = utf16_pos + ch.to_string().length()
    if next_utf16_pos > target {
      return item_pos
    }
    item_pos += 1
    if next_utf16_pos == target {
      return item_pos
    }
    utf16_pos = next_utf16_pos
  }
  item_pos
}

///|
fn AuthorityCore::insert_text(
  self : AuthorityCore,
  pos : @text.Pos,
  text : String,
) -> Unit raise {
  self.doc.insert(pos, text)
}

///|
fn AuthorityCore::delete_range(
  self : AuthorityCore,
  range : @text.Range,
) -> Unit raise {
  self.doc.delete_range(range)
}

///|
fn AuthorityCore::replace_range(
  self : AuthorityCore,
  range : @text.Range,
  inserted : String,
) -> Unit raise {
  self.doc.replace_range(range, inserted)
}

///|
fn AuthorityCore::replace_range_and_record(
  self : AuthorityCore,
  range : @text.Range,
  inserted : String,
  timestamp_ms : Int32,
) -> Unit raise {
  self.doc.replace_range_and_record(range, inserted, self.undo, timestamp_ms~)
}

///|
fn AuthorityCore::stop_capturing(self : AuthorityCore) -> Unit {
  self.undo.stop_capturing()
}

///|
priv enum DeleteDirection {
  Forward
  Backward
}

///|
fn plan_cursor_delete(
  source : String,
  cursor : Int32,
  direction : DeleteDirection,
) -> @text_change.Edit? {
  match direction {
    Forward => {
      let start = @moji.prev_grapheme_boundary(source, cursor)
      guard start < source.length() else { return None }
      Some({
        start,
        end: @moji.next_grapheme_boundary(source, start + 1),
        text: "",
      })
    }
    Backward => {
      let end = @moji.next_grapheme_boundary(source, cursor)
      guard end > 0 else { return None }
      Some({
        start: @moji.prev_grapheme_boundary(source, end - 1),
        end,
        text: "",
      })
    }
  }
}

///|
fn[T] SyncEditor::insert_at_cursor(
  self : SyncEditor[T],
  text : String,
  timestamp_ms : Int32?,
) -> Unit raise {
  self.ensure_parser_healthy()
  self.reject_projection_observer_reentry()
  errdefer self.settle_interrupted_mutation()
  self.taint_pending_transforms()
  let before_version = self.authority.doc.version()
  let old_source = self.authority.get_text()
  let start = @moji.prev_grapheme_boundary(old_source, self.interaction.cursor)
  self.interaction.set_cursor(start)
  let pos = @text.Pos::at(utf16_offset_to_item_pos(old_source, start))
  match timestamp_ms {
    Some(time) => self.authority.insert_and_record(pos, text, time)
    None => self.authority.insert_text(pos, text)
  }
  let after_version = self.authority.doc.version()
  if after_version != before_version {
    self.observe_authority_acceptance()
  }
  let new_source = self.authority.get_text()
  self.interaction.set_cursor_next_grapheme_boundary(
    new_source,
    start + text.length(),
  )
  self.apply_local_text_change(
    old_source,
    new_source,
    { start, end: start, text, },
    before_version~,
    after_version~,
  )
}

///|
fn[T] SyncEditor::delete_at_cursor(
  self : SyncEditor[T],
  direction : DeleteDirection,
  timestamp_ms : Int32?,
) -> Bool raise Failure {
  self.ensure_parser_healthy()
  self.reject_projection_observer_reentry()
  errdefer self.settle_interrupted_mutation()
  self.taint_pending_transforms()
  let before_version = self.authority.doc.version()
  let old_source = self.authority.get_text()
  guard plan_cursor_delete(old_source, self.interaction.cursor, direction)
    is Some(edit) else {
    return false
  }
  self.interaction.set_cursor(
    match direction {
      Forward => edit.start
      Backward => edit.end
    },
  )
  try {
    let range = @text.Range::from_ints(
      utf16_offset_to_item_pos(old_source, edit.start),
      utf16_offset_to_item_pos(old_source, edit.end),
    )
    match timestamp_ms {
      Some(time) => self.authority.delete_range_and_record(range, time)
      None => self.authority.delete_range(range)
    }
  } catch {
    error => return self.reject_mutation(error)
  }
  let after_version = self.authority.doc.version()
  if after_version != before_version {
    self.observe_authority_acceptance()
  }
  let new_source = self.authority.get_text()
  match direction {
    Forward =>
      self.interaction.set_cursor_next_grapheme_boundary(
        new_source,
        clamp_utf16_offset(new_source, self.interaction.cursor),
      )
    Backward => self.interaction.set_cursor(edit.start)
  }
  self.apply_local_text_change(
    old_source,
    new_source,
    edit,
    before_version~,
    after_version~,
  )
  true
}

///|
pub fn[T] SyncEditor::insert(self : SyncEditor[T], text : String) -> Unit raise {
  self.insert_at_cursor(text, None)
}

///|
pub fn[T] SyncEditor::delete(self : SyncEditor[T]) -> Bool raise Failure {
  self.delete_at_cursor(Forward, None)
}

///|
pub fn[T] SyncEditor::backspace(self : SyncEditor[T]) -> Bool raise Failure {
  self.delete_at_cursor(Backward, None)
}

///|
pub fn[T] SyncEditor::move_cursor(
  self : SyncEditor[T],
  position : Int32,
) -> Unit raise Failure {
  let text = self.authority.get_text()
  self.interaction.set_cursor_prev_grapheme_boundary(
    text,
    clamp_utf16_offset(text, position),
  )
}

///|
pub fn[T] SyncEditor::move_cursor_left_grapheme(
  self : SyncEditor[T],
) -> Unit raise Failure {
  if self.interaction.cursor == 0 {
    return
  }
  self.interaction.set_cursor_prev_grapheme_boundary(
    self.authority.get_text(),
    self.interaction.cursor - 1,
  )
}

///|
pub fn[T] SyncEditor::move_cursor_right_grapheme(
  self : SyncEditor[T],
) -> Unit raise Failure {
  let text = self.authority.get_text()
  if self.interaction.cursor == text.length() {
    return
  }
  self.interaction.set_cursor_next_grapheme_boundary(
    text,
    self.interaction.cursor + 1,
  )
}

///|
/// Word-navigation policy (VS Code-style) over moji's raw UAX #29
/// boundaries: left lands at word start, right at word end, whitespace is
/// skipped, punctuation runs are single units. See `word_nav.mbt`.
pub fn[T] SyncEditor::move_cursor_left_word(
  self : SyncEditor[T],
) -> Unit raise Failure {
  self.interaction.set_cursor(
    prev_word_stop(self.authority.get_text(), self.interaction.cursor),
  )
}

///|
pub fn[T] SyncEditor::move_cursor_right_word(
  self : SyncEditor[T],
) -> Unit raise Failure {
  self.interaction.set_cursor(
    next_word_stop(self.authority.get_text(), self.interaction.cursor),
  )
}

///|
pub fn[T] SyncEditor::get_text(self : SyncEditor[T]) -> String raise Failure {
  self.authority.get_text()
}

///|
pub fn[T] SyncEditor::get_cursor(self : SyncEditor[T]) -> Int32 {
  self.interaction.cursor
}

///|
fn[T] SyncEditor::apply_replace_span(
  self : SyncEditor[T],
  old_source : String,
  start : Int32,
  deleted_len : Int32,
  inserted : String,
  timestamp_ms : Int32,
  record_undo : Bool,
) -> Bool raise Failure {
  // The Raw append path already validated an end insertion. TextState.len()
  // is the exact item position and avoids scanning the whole UTF-16 source
  // twice just to convert the same endpoint.
  let (item_start, item_end) = if start == old_source.length() &&
    deleted_len == 0 {
    let end = self.authority.len()
    (end, end)
  } else {
    (
      utf16_offset_to_item_pos(old_source, start),
      utf16_offset_to_item_pos(old_source, start + deleted_len),
    )
  }
  let range = @text.Range::from_ints(item_start, item_end) catch {
    _ => return false
  }
  if record_undo {
    self.authority.replace_range_and_record(range, inserted, timestamp_ms) catch {
      error => return self.reject_mutation(error)
    }
  } else {
    self.authority.replace_range(range, inserted) catch {
      error => return self.reject_mutation(error)
    }
  }
  true
}

///|
/// Commit one prevalidated Loom fix as a single externally observable source
/// transition. The fix owns source/range validation; this shell records its
/// replacements end-to-start, then reconciles cursors and the parser once.
fn[T] SyncEditor::apply_diagnostic_fix_candidate(
  self : SyncEditor[T],
  source_id : @diagnostic.SourceId,
  fix : @diagnostic.DiagnosticFix,
  timestamp_ms : Int32,
) -> Bool raise Failure {
  self.ensure_parser_healthy()
  self.reject_projection_observer_reentry()
  errdefer self.settle_interrupted_mutation()
  let before_version = self.authority.doc.version()
  let old_source = self.authority.get_text()
  let changes = @diagnostic_text_change.to_change_set(
    fix,
    source_id~,
    source=old_source[:],
  ) catch {
    _ => return false
  }
  let expected_source = changes.apply(old_source[:]) catch { _ => return false }
  self.taint_pending_transforms()
  self.authority.stop_capturing()
  let mut applied = true
  for edit in fix.edits.iter().collect().rev() {
    if applied {
      applied = self.apply_replace_span(
        self.authority.get_text(),
        edit.range.start.value,
        edit.range.length(),
        edit.replacement,
        timestamp_ms,
        true,
      )
    }
  }
  self.authority.stop_capturing()
  let after_version = self.authority.doc.version()
  if after_version != before_version {
    self.observe_authority_acceptance()
  }
  let new_source = self.authority.get_text()
  self.interaction.set_cursor_next_grapheme_boundary(
    new_source,
    clamp_utf16_offset(new_source, self.interaction.cursor),
  )
  let continuation = if old_source == new_source {
    ProjectionContinuation::SourceUnchanged
  } else if applied && new_source == expected_source {
    ProjectionContinuation::Replay(changes)
  } else {
    ProjectionContinuation::NeedsSeed
  }
  self.settle_text_change(
    old_source, new_source, before_version, after_version, continuation,
  )
  applied && new_source == expected_source
}

///|
fn splice_in_bounds(length : Int32, start : Int32, deleted_len : Int32) -> Bool {
  start >= 0 &&
  start <= length &&
  deleted_len >= 0 &&
  deleted_len <= length - start
}

///|
fn plan_splice(
  source : String,
  start : Int32,
  deleted_len : Int32,
  inserted : String,
  policy : SplicePolicy,
) -> @text_change.Edit? {
  match policy {
    ExactBoundaries => {
      guard splice_in_bounds(source.length(), start, deleted_len) else {
        return None
      }
      let end = start + deleted_len
      let boundaries = @moji.grapheme_boundaries(source)
      if boundaries.binary_search(start) is Err(_) ||
        boundaries.binary_search(end) is Err(_) {
        None
      } else {
        Some({ start, end, text: inserted, })
      }
    }
    SnapToGrapheme => Some(snap_splice(source, start, deleted_len, inserted))
  }
}

///|
fn snap_splice(
  source : String,
  start : Int32,
  deleted_len : Int32,
  inserted : String,
) -> @text_change.Edit {
  let offset = clamp_utf16_offset(source, start)
  let count = deleted_len.clamp(min=0, max=source.length() - offset)
  let left = @moji.prev_grapheme_boundary(source, offset)
  let right = if count == 0 {
    left
  } else {
    @moji.next_grapheme_boundary(source, offset + count)
  }
  { start: left, end: right, text: inserted, }
}

///|
/// Resolve every range on the same source. ChangeSet validates individual
/// replacements before sorting or joining adjacent hunks.
fn plan_span_changes(
  source : String,
  spans : ArrayView[@core.SpanEdit],
) -> @text_change.ChangeSet raise @text_change.ChangeError {
  let edits = spans.map(span => {
    guard splice_in_bounds(source.length(), span.start, span.delete_len) else {
      raise @text_change.ChangeError::InvalidLength
    }
    snap_splice(source, span.start, span.delete_len, span.inserted)
  })
  @text_change.ChangeSet(source=source[:], edits=edits[:])
}

///|
fn[T] SyncEditor::apply_text_edit_mutation_only(
  self : SyncEditor[T],
  old_source : String,
  start : Int32,
  deleted_len : Int32,
  inserted : String,
  timestamp_ms : Int32,
  record_undo : Bool,
  policy : SplicePolicy,
) -> @text_change.Edit? raise Failure {
  let resolved = editor_perf_measure("applyEditPolicy", () => {
    plan_splice(old_source, start, deleted_len, inserted, policy)
  })
  guard resolved is Some(edit) else { return None }
  guard editor_perf_measure("crdtReplace", () => {
    self.apply_replace_span(
      old_source,
      edit.start,
      edit.deleted_length(),
      edit.text,
      timestamp_ms,
      record_undo,
    )
  }) else {
    return None
  }
  Some(edit)
}

///|
fn[T] SyncEditor::apply_text_edit_with_policy(
  self : SyncEditor[T],
  start : Int32,
  deleted_len : Int32,
  inserted : String,
  timestamp_ms : Int32,
  record_undo : Bool,
  move_cursor_to_edit_end : Bool,
  policy : SplicePolicy,
) -> Bool raise Failure {
  self.ensure_parser_healthy()
  self.reject_projection_observer_reentry()
  errdefer self.settle_interrupted_mutation()
  let before_version = self.authority.doc.version()
  let old_source = editor_perf_measure("applyEditOldSnapshot", () => {
    self.authority.get_text()
  })
  guard self.apply_text_edit_mutation_only(
      old_source, start, deleted_len, inserted, timestamp_ms, record_undo, policy,
    )
    is Some(applied_edit) else {
    return false
  }
  let after_version = self.authority.doc.version()
  if after_version != before_version {
    self.observe_authority_acceptance()
  }
  let new_text = editor_perf_measure("applyEditNewSnapshot", () => {
    self.authority.get_text()
  })
  if move_cursor_to_edit_end {
    self.interaction.set_cursor_next_grapheme_boundary(
      new_text,
      applied_edit.start + applied_edit.text.length(),
    )
  } else {
    self.interaction.set_cursor_next_grapheme_boundary(
      new_text,
      clamp_utf16_offset(new_text, self.interaction.cursor),
    )
  }
  editor_perf_measure("localTextChange", () => {
    self.apply_local_text_change(
      old_source,
      new_text,
      applied_edit,
      before_version~,
      after_version~,
    )
  })
  true
}

///|
/// Implementation-detail funnel for all text-changing paths (insert, delete,
/// backspace, apply_text_edit_with_policy, structural edits). The `_internal`
/// suffix marks it as private API per the Canopy library API boundary decision
/// (`docs/decisions/2026-06-11-library-api-boundary.md`). External library
/// consumers should call the higher-level `apply_text_edit_*` / `insert` /
/// `delete` methods instead.
fn[T] SyncEditor::apply_text_edit_internal(
  self : SyncEditor[T],
  start : Int32,
  deleted_len : Int32,
  inserted : String,
  timestamp_ms : Int32,
  record_undo : Bool,
  move_cursor_to_edit_end : Bool,
) -> Bool raise Failure {
  self.apply_text_edit_with_policy(
    start,
    deleted_len,
    inserted,
    timestamp_ms,
    record_undo,
    move_cursor_to_edit_end,
    SnapToGrapheme,
  )
}

///|
pub fn[T] SyncEditor::apply_text_edit(
  self : SyncEditor[T],
  start : Int32,
  deleted_len : Int32,
  inserted : String,
  timestamp_ms : Int32,
) -> Unit raise Failure {
  self.ensure_parser_healthy()
  self.taint_pending_transforms()
  ignore(
    self.apply_text_edit_internal(
      start, deleted_len, inserted, timestamp_ms, true, true,
    ),
  )
}

///|
pub fn[T] SyncEditor::apply_text_edit_exact(
  self : SyncEditor[T],
  start : Int32,
  deleted_len : Int32,
  inserted : String,
  timestamp_ms : Int32,
) -> Bool raise Failure {
  editor_perf_scope(() => {
    self.ensure_parser_healthy()
    self.taint_pending_transforms()
    self.apply_text_edit_with_policy(
      start,
      deleted_len,
      inserted,
      timestamp_ms,
      true,
      true,
      ExactBoundaries,
    )
  })
}

///|
/// Replace the document text with `new_text` and return the exact splice used
/// together with whether the edit was accepted.
///
/// Like `set_text`, this is a bulk synchronization operation: it does not
/// record undo history and moves the cursor to the end of the replacement.
/// Returning the splice lets façade callers reuse the text-diff result when
/// they need to publish a transform alongside the edit.
pub fn[T] SyncEditor::set_text_with_change(
  self : SyncEditor[T],
  new_text : String,
) -> (@text_change.Edit, Bool) raise Failure {
  self.ensure_parser_healthy()
  self.reject_projection_observer_reentry()
  errdefer self.settle_interrupted_mutation()
  let old_text = self.authority.get_text()
  let splice = @snapshot_text.plan_splice(old_text, new_text)
  if splice.is_noop() {
    return (splice, true)
  }
  self.taint_pending_transforms()
  let accepted = self.apply_text_edit_internal(
    splice.start,
    splice.deleted_length(),
    splice.text,
    0,
    false,
    true,
  )
  (splice, accepted)
}

///|
/// Replace the document text with `new_text` via a single range edit.
///
/// **CRDT position caveat:** `replace_range` inserts all characters as a
/// contiguous batch, so the internal FugueMax tree has no interleaving
/// points between them. A subsequent `insert` / `insert_and_record` at
/// position 0 may resolve to the *end* of the batch rather than prepending,
/// because FugueMax's tie-breaking places the new character after the
/// batch's root. Use `set_text` only for bulk initialization or
/// synchronization; for interactive typing, prefer the per-character
/// `insert` / `insert_and_record` methods which create proper interleaving
/// points. See `resolve_applied_edit` in `sync_editor_parser.mbt` for how
/// the cursor adjustment layer compensates for this divergence.
pub fn[T] SyncEditor::set_text(
  self : SyncEditor[T],
  new_text : String,
) -> Unit raise Failure {
  ignore(self.set_text_with_change(new_text))
}

///|
/// Insert text at a specific position without moving the cursor.
/// Records the operation for undo. Used by ProseMirror bridge.
pub fn[T] SyncEditor::insert_at(
  self : SyncEditor[T],
  position : Int32,
  text : String,
  timestamp_ms : Int32,
) -> Unit raise Failure {
  self.ensure_parser_healthy()
  let text_len = self.authority.len()
  if position < 0 || position > text_len {
    return
  }
  self.taint_pending_transforms()
  ignore(
    self.apply_text_edit_internal(position, 0, text, timestamp_ms, true, false),
  )
}

///|
/// Delete the character at a specific position without moving the cursor.
/// Records the operation for undo. Returns false if position is out of bounds.
/// Used by ProseMirror bridge.
pub fn[T] SyncEditor::delete_at(
  self : SyncEditor[T],
  position : Int32,
  timestamp_ms : Int32,
) -> Bool raise Failure {
  self.ensure_parser_healthy()
  let text_len = self.authority.len()
  if position < 0 || position >= text_len {
    return false
  }
  self.taint_pending_transforms()
  ignore(
    self.apply_text_edit_internal(position, 1, "", timestamp_ms, true, false),
  )
  true
}

///|
pub fn[T] SyncEditor::set_text_and_record(
  self : SyncEditor[T],
  new_text : String,
  timestamp_ms : Int32,
) -> Unit raise Failure {
  editor_perf_scope(() => self.set_text_and_record_impl(new_text, timestamp_ms))
}

///|
fn[T] SyncEditor::set_text_and_record_impl(
  self : SyncEditor[T],
  new_text : String,
  timestamp_ms : Int32,
) -> Unit raise Failure {
  self.ensure_parser_healthy()
  let old_text = editor_perf_measure("setTextOldSnapshot", () => {
    self.authority.get_text()
  })
  if old_text == new_text {
    return
  }
  self.taint_pending_transforms()
  let splice = editor_perf_measure("setTextFullDiff", () => {
    @snapshot_text.plan_splice(old_text, new_text)
  })
  ignore(
    editor_perf_measure("setTextApply", () => {
      self.apply_text_edit_internal(
        splice.start,
        splice.deleted_length(),
        splice.text,
        timestamp_ms,
        true,
        false,
      )
    }),
  )
}
