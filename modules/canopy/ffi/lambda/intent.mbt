// Lambda editor intent handling — text intents, structural intents, tree edits, ProseMirror bridge.

///|
/// Insert text at a specific position without moving the cursor.
/// Records the operation for undo. Used by ProseMirror bridge.
#export_name("insert_at")
pub fn insert_at(
  handle : Int32,
  position : Int32,
  text : String,
  timestamp_ms : Int32,
) -> Unit raise {
  match lambda_registry.get(handle) {
    Some(h) => h.editor.insert_at(position, text, timestamp_ms)
    None => ()
  }
}

///|
/// Delete the character at a specific position without moving the cursor.
/// Records the operation for undo. Returns false if position is out of bounds.
/// Used by ProseMirror bridge.
#export_name("delete_at")
pub fn delete_at(
  handle : Int32,
  position : Int32,
  timestamp_ms : Int32,
) -> Bool raise {
  match lambda_registry.get(handle) {
    Some(h) => h.editor.delete_at(position, timestamp_ms)
    None => false
  }
}

///|
/// Apply a structural tree edit from a JSON-encoded TreeEditOp.
/// Returns "ok" on success, or "error: <message>" on failure.
#export_name("apply_tree_edit_json")
pub fn apply_tree_edit_json(
  handle : Int32,
  op_json : String,
  timestamp_ms : Int32,
) -> String raise {
  match lambda_registry.get(handle) {
    Some(h) => {
      let json = @json.parse(op_json) catch {
        _ => return "error: invalid JSON"
      }
      try {
        let op = @lang_lambda.parse_tree_edit_op(json)
        match
          @lang_lambda.apply_lambda_tree_edit(
            h.editor,
            h.companion,
            op,
            timestamp_ms,
          ) {
          Ok(_) => "ok"
          Err(err) => "error: " + map_edit_error(err).message()
        }
      } catch {
        Failure::Failure(_) as failure => raise failure
        @editor.TreeEditError::ExpectedJsonObject as error =>
          "error: " + error.message()
        @editor.TreeEditError::MissingField(..) as error =>
          "error: " + error.message()
        @editor.TreeEditError::FieldMustBeString(..) as error =>
          "error: " + error.message()
        @editor.TreeEditError::FieldMustBeNumber(..) as error =>
          "error: " + error.message()
        @editor.TreeEditError::UnknownBop(..) as error =>
          "error: " + error.message()
        @editor.TreeEditError::UnknownOpType(..) as error =>
          "error: " + error.message()
        @editor.TreeEditError::ProjectionUnavailable as error =>
          "error: " + error.message()
        @editor.TreeEditError::UnhandledOperation(..) as error =>
          "error: " + error.message()
        @editor.TreeEditError::NodeNotInSourceMap(..) as error =>
          "error: " + error.message()
        @editor.TreeEditError::NodeNotInRegistry(..) as error =>
          "error: " + error.message()
        @editor.TreeEditError::TextTransformFailed(..) as error =>
          "error: " + error.message()
        @editor.TreeEditError::ProjectionEdit(..) as error =>
          "error: " + error.message()
        error => raise error
      }
    }
    None => "error: no editor"
  }
}

///|
/// Snap-splice variant: endpoints are expanded to enclosing grapheme
/// boundaries per §1.1. For exact-splice semantics that reject non-boundary
/// endpoints, use `handle_text_intent_checked`.
#export_name("handle_text_intent")
pub fn handle_text_intent(
  handle : Int32,
  from : Int32,
  deleted_len : Int32,
  insert : String,
  timestamp_ms : Int32,
) -> Unit raise {
  match lambda_registry.get(handle) {
    Some(h) => h.editor.apply_text_edit(from, deleted_len, insert, timestamp_ms)
    None => ()
  }
}

///|
/// Exact-splice variant: returns `false` if the splice endpoints are not
/// grapheme boundaries OR are out of bounds. Doc unchanged on rejection. Used
/// by the JS bridge (`bridge.ts::applySpliceChanges`) to maintain its own
/// posOffset bookkeeping; silently snapping inside the seam would cause the
/// bookkeeping to drift.
#export_name("handle_text_intent_checked")
pub fn handle_text_intent_checked(
  handle : Int32,
  from : Int32,
  deleted_len : Int32,
  insert : String,
  timestamp_ms : Int32,
) -> Bool raise {
  match lambda_registry.get(handle) {
    Some(h) =>
      h.editor.apply_text_edit_exact(from, deleted_len, insert, timestamp_ms)
    None => false
  }
}

///|
/// Apply one opaque diagnostic-fix selection against the exact publication
/// snapshot that produced it. Stale, unknown, or cross-editor IDs are rejected
/// without changing source text.
#export_name("handle_diagnostic_fix_intent")
pub fn handle_diagnostic_fix_intent(
  handle : Int32,
  snapshot_id : Int32,
  diagnostic_id : Int32,
  fix_id : Int32,
  timestamp_ms : Int32,
) -> Bool raise {
  match lambda_registry.get(handle) {
    Some(h) =>
      lambda_registry
      .view_state(handle)
      .apply_diagnostic_fix(
        h.editor,
        snapshot_id~,
        diagnostic_id~,
        fix_id~,
        timestamp_ms~,
      )
    None => false
  }
}

///|
#export_name("handle_undo")
pub fn handle_undo(handle : Int32) -> Bool raise Failure {
  undo_manager_undo(handle)
}

///|
#export_name("handle_redo")
pub fn handle_redo(handle : Int32) -> Bool raise Failure {
  undo_manager_redo(handle)
}

///|
/// Apply a structural edit intent with optional params.
/// params_json is a JSON object string like '{"var_name":"x"}' or ''.
#export_name("handle_structural_intent")
pub fn handle_structural_intent(
  handle : Int32,
  op : String,
  node_id_str : String,
  timestamp_ms : Int32,
  params_json : String,
) -> String raise {
  let m : Map[String, Json] = Map([])
  m["type"] = Json(op)
  let node_id_int = @string.parse_int(node_id_str) catch {
    _ => return "error: invalid node_id"
  }
  m["node_id"] = Json(node_id_int)
  // Merge extra params (var_name, new_name, op, etc.)
  if params_json != "" {
    try {
      match @json.parse(params_json) {
        Json::Object(pm) =>
          for k, v in pm {
            m[k] = v
          }
        _ => ()
      }
    } catch {
      _ => ()
    }
  }
  apply_tree_edit_json(handle, Json::object(m).stringify(), timestamp_ms)
}
