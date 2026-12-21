// Undo integration for SyncEditor.

///|
fn AuthorityCore::can_undo(self : AuthorityCore) -> Bool {
  self.undo.can_undo()
}

///|
fn AuthorityCore::can_redo(self : AuthorityCore) -> Bool {
  self.undo.can_redo()
}

///|
fn AuthorityCore::set_tracking(self : AuthorityCore, enabled : Bool) -> Unit {
  self.undo.set_tracking(enabled)
}

///|
fn AuthorityCore::clear_undo(self : AuthorityCore) -> Unit {
  self.undo.clear()
}

///|
fn AuthorityCore::insert_and_record(
  self : AuthorityCore,
  pos : @text.Pos,
  text : String,
  timestamp_ms : Int32,
) -> Unit raise {
  self.doc.insert_and_record(pos, text, self.undo, timestamp_ms~)
}

///|
fn AuthorityCore::delete_range_and_record(
  self : AuthorityCore,
  range : @text.Range,
  timestamp_ms : Int32,
) -> Unit raise {
  self.doc.delete_range_and_record(range, self.undo, timestamp_ms~)
}

///|
fn AuthorityCore::undo_history(self : AuthorityCore) -> Bool raise {
  self.undo.undo(self.doc)
}

///|
fn AuthorityCore::redo_history(self : AuthorityCore) -> Bool raise {
  self.undo.redo(self.doc)
}

///|
pub fn[T] SyncEditor::insert_and_record(
  self : SyncEditor[T],
  text : String,
  timestamp_ms : Int32,
) -> Unit raise {
  self.insert_at_cursor(text, Some(timestamp_ms))
}

///|
pub fn[T] SyncEditor::delete_and_record(
  self : SyncEditor[T],
  timestamp_ms : Int32,
) -> Bool raise Failure {
  self.delete_at_cursor(Forward, Some(timestamp_ms))
}

///|
pub fn[T] SyncEditor::backspace_and_record(
  self : SyncEditor[T],
  timestamp_ms : Int32,
) -> Bool raise Failure {
  self.delete_at_cursor(Backward, Some(timestamp_ms))
}

///|
priv enum HistoryAction {
  Undo
  Redo
}

///|
/// Return the export base only after history and the projection have settled.
fn[T] SyncEditor::apply_history(
  self : SyncEditor[T],
  action : HistoryAction,
) -> @text.Version? raise Failure {
  self.ensure_parser_healthy()
  self.reject_projection_observer_reentry()
  errdefer self.settle_interrupted_mutation()
  self.taint_pending_transforms()
  let before_version = self.authority.doc.version()
  let old_source = self.authority.get_text()
  let success = try {
    let changed = match action {
      Undo => self.authority.undo_history()
      Redo => self.authority.redo_history()
    }
    guard changed else { return None }
    let new_source = self.authority.get_text()
    self.adjust_cursor()
    self.adjust_peer_cursors_after_text_change(old_source, new_source)
    self.mark_dirty()
    true
  } catch {
    error => self.reject_mutation(error)
  }
  guard success else { return None }
  Some(before_version)
}

///|
fn[T] SyncEditor::apply_history_and_export(
  self : SyncEditor[T],
  action : HistoryAction,
) -> @text.SyncMessage? raise Failure {
  guard self.apply_history(action) is Some(base) else { return None }
  // The history operation has committed even if its optional export fails.
  Some(self.authority.export_since(base)) catch {
    _ => None
  }
}

///|
pub fn[T] SyncEditor::undo(self : SyncEditor[T]) -> Bool raise Failure {
  self.apply_history(Undo) is Some(_)
}

///|
pub fn[T] SyncEditor::redo(self : SyncEditor[T]) -> Bool raise Failure {
  self.apply_history(Redo) is Some(_)
}

///|
/// Undo and return the inverse operations for peer broadcast when available.
pub fn[T] SyncEditor::undo_and_export(
  self : SyncEditor[T],
) -> @text.SyncMessage? raise Failure {
  self.apply_history_and_export(Undo)
}

///|
/// Redo and return the operations for peer broadcast when available.
pub fn[T] SyncEditor::redo_and_export(
  self : SyncEditor[T],
) -> @text.SyncMessage? raise Failure {
  self.apply_history_and_export(Redo)
}

///|
pub fn[T] SyncEditor::can_undo(self : SyncEditor[T]) -> Bool {
  self.authority.can_undo()
}

///|
pub fn[T] SyncEditor::can_redo(self : SyncEditor[T]) -> Bool {
  self.authority.can_redo()
}

///|
pub fn[T] SyncEditor::set_tracking(
  self : SyncEditor[T],
  enabled : Bool,
) -> Unit raise Failure {
  self.ensure_parser_healthy()
  self.authority.set_tracking(enabled)
}

///|
pub fn[T] SyncEditor::clear_undo(self : SyncEditor[T]) -> Unit raise Failure {
  self.ensure_parser_healthy()
  self.authority.clear_undo()
}
