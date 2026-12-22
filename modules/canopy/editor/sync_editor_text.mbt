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
priv enum Capture {
  Unrecorded
  Typing(Int32)
  Isolated
}

///|
/// A cursor command joins typing history only when the host supplies a time.
fn Capture::from_timestamp(timestamp_ms : Int32?) -> Capture {
  match timestamp_ms {
    Some(time) => Typing(time)
    None => Unrecorded
  }
}

///|
fn capture_policy(
  tracking : Bool,
  timeout : Int32,
  previous : Int32?,
  command : Capture,
) -> @text.UndoPolicy {
  if !tracking || command is Unrecorded {
    return NoHistory
  }
  if command is Typing(time) && previous is Some(last) && time - last < timeout {
    JoinPrevious
  } else {
    NewGroup
  }
}

///|
fn AuthorityCore::policy(
  self : AuthorityCore,
  command : Capture,
) -> @text.UndoPolicy {
  capture_policy(
    self.tracking,
    self.capture_timeout_ms,
    self.last_recorded,
    command,
  )
}

///|
fn[T] SyncEditor::begin_edit(
  self : SyncEditor[T],
) -> @text.TextSnapshot raise Failure {
  self.ensure_parser_healthy()
  self.reject_projection_observer_reentry()
  editor_perf_measure("applyEditOldSnapshot", () => self.authority.snapshot())
}

///|
fn[T] SyncEditor::submit_splice(
  self : SyncEditor[T],
  base : @text.TextSnapshot,
  edit : @text_change.Edit,
  capture : Capture,
  cursor : CursorIntent,
  hint~ : HintIntent = Taint,
) -> @text.TextUpdate? raise Failure {
  let outcome = editor_perf_measure("crdtReplace", () => {
    self.authority.session.edit(
      base.version,
      edit,
      undo=self.authority.policy(capture),
    )
  })
  self.settle_applied_update(base, outcome, cursor, hint, capture)
}

///|
fn[T] SyncEditor::submit_batch(
  self : SyncEditor[T],
  base : @text.TextSnapshot,
  changes : @text_change.ChangeSet,
  cursor : CursorIntent,
  hint : HintIntent,
) -> @text.TextUpdate? raise Failure {
  let outcome = editor_perf_measure("crdtReplace", () => {
    self.authority.session.edit_many(
      base.version,
      changes,
      undo=self.authority.policy(Isolated),
    )
  })
  guard self.settle_applied_update(base, outcome, cursor, hint, Isolated)
    is Some(update) else {
    return None
  }
  guard changes == update.change_set() else {
    fail("committed spans differ from the planned trace")
  }
  Some(update)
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
  let base = self.begin_edit()
  let start = @moji.prev_grapheme_boundary(base.text, self.get_cursor())
  let capture = Capture::from_timestamp(timestamp_ms)
  let outcome = self.authority.session.edit(
    base.version,
    { start, end: start, text, },
    undo=self.authority.policy(capture),
  )
  if outcome is Rejected(InvalidChange(InvalidText)) {
    raise @text.TextError::InvalidText(detail="malformed UTF-16")
  }
  guard self.settle_applied_update(
      base,
      outcome,
      EditEnd(start),
      Taint,
      capture,
    )
    is Some(_) else {
    fail("authority rejected insertion")
  }
}

///|
fn[T] SyncEditor::delete_at_cursor(
  self : SyncEditor[T],
  direction : DeleteDirection,
  timestamp_ms : Int32?,
) -> Bool raise Failure {
  let base = self.begin_edit()
  let cursor = self.get_cursor()
  guard plan_cursor_delete(base.text, cursor, direction) is Some(edit) else {
    return false
  }
  let intent : CursorIntent = match direction {
    Forward => ForwardDelete(cursor)
    Backward => EditEnd(edit.start)
  }
  let capture = Capture::from_timestamp(timestamp_ms)
  self.submit_splice(base, edit, capture, intent) is Some(_)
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
fn[T] SyncEditor::apply_diagnostic_fix_candidate(
  self : SyncEditor[T],
  source_id : @diagnostic.SourceId,
  fix : @diagnostic.DiagnosticFix,
  _timestamp_ms : Int32,
) -> Bool raise Failure {
  let base = self.begin_edit()
  let changes = @diagnostic_text_change.to_change_set(
    fix,
    source_id~,
    source=base.text[:],
  ) catch {
    _ => return false
  }
  let expected = changes.apply(base.text) catch { _ => return false }
  guard self.submit_batch(base, changes, Preserve, Taint) is Some(_) else {
    return false
  }
  guard self.projection.parser.current_snapshot().source == expected else {
    fail("committed diagnostic fix does not match its expected result")
  }
  true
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
) -> (@text_change.ChangeSet, Array[@core.SpanEdit]) raise @text_change.ChangeError {
  let edits = spans.map(span => {
    guard splice_in_bounds(source.length(), span.start, span.delete_len) else {
      raise @text_change.ChangeError::InvalidLength
    }
    snap_splice(source, span.start, span.delete_len, span.inserted)
  })
  let changes = @text_change.ChangeSet(source=source[:], edits=edits[:])
  let trace : Array[@core.SpanEdit] = edits.map(e => {
    start: e.start,
    delete_len: e.deleted_length(),
    inserted: e.text,
  })
  (changes, trace)
}

///|
pub fn[T] SyncEditor::apply_text_edit(
  self : SyncEditor[T],
  start : Int32,
  deleted_len : Int32,
  inserted : String,
  timestamp_ms : Int32,
) -> Unit raise Failure {
  let base = self.begin_edit()
  guard plan_splice(base.text, start, deleted_len, inserted, SnapToGrapheme)
    is Some(edit) else {
    fail("invalid splice")
  }
  guard self.submit_splice(
      base,
      edit,
      Typing(timestamp_ms),
      EditEnd(edit.start),
    )
    is Some(_) else {
    fail("authority rejected text edit")
  }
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
    let base = self.begin_edit()
    guard editor_perf_measure("applyEditPolicy", () => {
        plan_splice(base.text, start, deleted_len, inserted, ExactBoundaries)
      })
      is Some(edit) else {
      return false
    }
    guard self.submit_splice(base, edit, Typing(timestamp_ms), EditEnd(start))
      is Some(update) else {
      return false
    }
    let applied = update.change_set()
    guard (edit.is_noop() && applied.is_empty()) ||
      applied.iter().collect() == [edit] else {
      fail("committed edit differs from the exact request")
    }
    true
  })
}

///|
/// Bulk synchronization reports the applied splice for Markdown receipts.
/// An equal snapshot has an empty receipt at the end of the source.
pub fn[T] SyncEditor::set_text_with_change(
  self : SyncEditor[T],
  new_text : String,
) -> (@text_change.Edit, Bool) raise Failure {
  let base = self.begin_edit()
  let splice = @snapshot_text.plan_splice(base.text, new_text)
  if splice.is_noop() {
    return (splice, true)
  }
  guard self.submit_splice(base, splice, Unrecorded, EditEnd(splice.start))
    is Some(update) else {
    return (splice, false)
  }
  guard update.change_set().iter().collect() is [applied] else {
    fail("committed bulk edit cannot be represented by a single splice")
  }
  (applied, true)
}

///|
/// Synchronize a snapshot without recording undo history.
pub fn[T] SyncEditor::set_text(
  self : SyncEditor[T],
  new_text : String,
) -> Unit raise Failure {
  guard self.set_text_with_change(new_text) is (_, true) else {
    fail("authority rejected bulk edit")
  }
}

///|
/// Insert at a UTF-16 position, preserving the numeric caret.
pub fn[T] SyncEditor::insert_at(
  self : SyncEditor[T],
  position : Int32,
  text : String,
  timestamp_ms : Int32,
) -> Unit raise Failure {
  let base = self.begin_edit()
  guard splice_in_bounds(base.text.length(), position, 0) else { return }
  let edit = snap_splice(base.text, position, 0, text)
  guard self.submit_splice(base, edit, Typing(timestamp_ms), Preserve)
    is Some(_) else {
    fail("authority rejected positional insertion")
  }
}

///|
/// Delete the grapheme at a UTF-16 position, preserving the numeric caret.
pub fn[T] SyncEditor::delete_at(
  self : SyncEditor[T],
  position : Int32,
  timestamp_ms : Int32,
) -> Bool raise Failure {
  let base = self.begin_edit()
  guard splice_in_bounds(base.text.length(), position, 1) else { return false }
  let edit = snap_splice(base.text, position, 1, "")
  self.submit_splice(base, edit, Typing(timestamp_ms), Preserve) is Some(_)
}

///|
pub fn[T] SyncEditor::set_text_and_record(
  self : SyncEditor[T],
  new_text : String,
  timestamp_ms : Int32,
) -> Unit raise Failure {
  editor_perf_scope(() => {
    let base = editor_perf_measure("setTextOldSnapshot", () => self.begin_edit())
    if base.text == new_text {
      return
    }
    let splice = editor_perf_measure("setTextFullDiff", () => {
      @snapshot_text.plan_splice(base.text, new_text)
    })
    guard editor_perf_measure("setTextApply", () => {
        self.submit_splice(base, splice, Typing(timestamp_ms), Preserve)
      })
      is Some(_) else {
      fail("authority rejected recorded bulk edit")
    }
  })
}
