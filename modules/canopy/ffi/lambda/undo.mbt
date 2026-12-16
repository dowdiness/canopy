// Lambda editor undo support — editor creation with undo, text mutation with undo recording,
// undo manager lifecycle.

///|
/// Create a new SyncEditor with undo support.
/// Returns a unique handle for this editor, or `-1` when `agent_id` is invalid.
#export_name("create_editor_with_undo")
pub fn create_editor_with_undo(
  agent_id : String,
  capture_timeout_ms : Int32,
) -> Int32 raise {
  assemble_lambda_handle(agent_id, capture_timeout_ms~).0
}

///|
/// Insert text at cursor position and record for undo
#export_name("insert_and_record")
pub fn insert_and_record(
  handle : Int32,
  text : String,
  timestamp_ms : Int32,
) -> Unit {
  match lambda_registry.get(handle) {
    Some(h) =>
      h.editor.insert_and_record(text, timestamp_ms) catch {
        error => println("insert_and_record failed: \{error.to_string()}")
      }
    None => ()
  }
}

///|
/// Delete character at cursor (forward delete) and record for undo
#export_name("delete_and_record")
pub fn delete_and_record(
  handle : Int32,
  timestamp_ms : Int32,
) -> Bool raise Failure {
  match lambda_registry.get(handle) {
    Some(h) => h.editor.delete_and_record(timestamp_ms)
    None => false
  }
}

///|
/// Delete character before cursor (backspace) and record for undo
#export_name("backspace_and_record")
pub fn backspace_and_record(
  handle : Int32,
  timestamp_ms : Int32,
) -> Bool raise Failure {
  match lambda_registry.get(handle) {
    Some(h) => h.editor.backspace_and_record(timestamp_ms)
    None => false
  }
}

///|
/// Set text content directly and record changes for undo
#export_name("set_text_and_record")
pub fn set_text_and_record(
  handle : Int32,
  new_text : String,
  timestamp_ms : Int32,
) -> Unit raise {
  match lambda_registry.get(handle) {
    Some(h) => h.editor.set_text_and_record(new_text, timestamp_ms)
    None => ()
  }
}

///|
/// Undo the last operation group.
#export_name("undo_manager_undo")
pub fn undo_manager_undo(handle : Int32) -> Bool raise Failure {
  match lambda_registry.get(handle) {
    Some(h) => h.editor.undo()
    None => false
  }
}

///|
/// Redo the last undone operation group.
#export_name("undo_manager_redo")
pub fn undo_manager_redo(handle : Int32) -> Bool raise Failure {
  match lambda_registry.get(handle) {
    Some(h) => h.editor.redo()
    None => false
  }
}

///|
/// Undo and return sync ops as JSON for peer broadcast.
/// Returns empty string if undo stack is empty.
#export_name("undo_and_export_json")
pub fn undo_and_export_json(handle : Int32) -> String raise Failure {
  match lambda_registry.get(handle) {
    Some(h) =>
      match h.editor.undo_and_export() {
        Some(msg) => msg.to_json_string()
        None => ""
      }
    None => ""
  }
}

///|
/// Redo and return sync ops as JSON for peer broadcast.
/// Returns empty string if redo stack is empty.
#export_name("redo_and_export_json")
pub fn redo_and_export_json(handle : Int32) -> String raise Failure {
  match lambda_registry.get(handle) {
    Some(h) =>
      match h.editor.redo_and_export() {
        Some(msg) => msg.to_json_string()
        None => ""
      }
    None => ""
  }
}

///|
/// Check if undo is possible
#export_name("undo_manager_can_undo")
pub fn undo_manager_can_undo(handle : Int32) -> Bool {
  match lambda_registry.get(handle) {
    Some(h) => h.editor.can_undo()
    None => false
  }
}

///|
/// Check if redo is possible
#export_name("undo_manager_can_redo")
pub fn undo_manager_can_redo(handle : Int32) -> Bool {
  match lambda_registry.get(handle) {
    Some(h) => h.editor.can_redo()
    None => false
  }
}

///|
/// Enable or disable undo tracking
#export_name("undo_manager_set_tracking")
pub fn undo_manager_set_tracking(
  handle : Int32,
  enabled : Bool,
) -> Unit raise Failure {
  match lambda_registry.get(handle) {
    Some(h) => h.editor.set_tracking(enabled)
    None => ()
  }
}

///|
/// Clear both undo and redo stacks
#export_name("undo_manager_clear")
pub fn undo_manager_clear(handle : Int32) -> Unit raise Failure {
  match lambda_registry.get(handle) {
    Some(h) => h.editor.clear_undo()
    None => ()
  }
}
