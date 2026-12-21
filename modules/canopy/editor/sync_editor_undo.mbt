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
  let base = self.begin_edit()
  self.authority.last_recorded = None
  let outcome = match action {
    Undo => self.authority.session.undo()
    Redo => self.authority.session.redo()
  }
  guard self.settle_applied_update(base, outcome, Preserve, Taint, Unrecorded)
    is Some(update) else {
    fail("authority rejected history operation")
  }
  if update.before == update.after {
    None
  } else {
    Some(update.before)
  }
}

///|

///|
fn[T] SyncEditor::apply_history_and_export(
  self : SyncEditor[T],
  action : HistoryAction,
) -> @text.SyncMessage? raise Failure {
  guard self.apply_history(action) is Some(base) else { return None }
  // The history operation has committed even if its optional export fails.
  Some(self.authority.session.export_since(base)) catch {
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
  self.authority.session.can_undo()
}

///|
pub fn[T] SyncEditor::can_redo(self : SyncEditor[T]) -> Bool {
  self.authority.session.can_redo()
}

///|
pub fn[T] SyncEditor::set_tracking(
  self : SyncEditor[T],
  enabled : Bool,
) -> Unit raise Failure {
  self.ensure_parser_healthy()
  self.reject_projection_observer_reentry()
  self.authority.tracking = enabled
}

///|
pub fn[T] SyncEditor::clear_undo(self : SyncEditor[T]) -> Unit raise Failure {
  self.ensure_parser_healthy()
  self.reject_projection_observer_reentry()
  self.authority.last_recorded = None
  self.authority.session.clear_undo()
}
