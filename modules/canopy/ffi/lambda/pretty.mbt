// Pretty-printer FFI — ViewNode tree and ViewPatch streams for formatted display

///|
let pretty_view_states : Map[Int32, @editor.ViewUpdateState] = Default::default()

///|
/// Get the pretty-printed ViewNode tree as JSON for a lambda editor.
/// Returns "null" if any protected read fails.
#export_name("get_pretty_view_json")
pub fn get_pretty_view_json(handle : Int32) -> String raise Failure {
  match lambda_registry.get(handle) {
    Some(h) => {
      let _ = match
        coordinator.read_protected(h.editor_id, h.cells.parser_ast) {
        Ok(v) => v
        Err(report) => {
          println("get_pretty_view_json ast read: \{report}")
          return "null"
        }
      }
      let _ = match
        coordinator.read_protected(h.editor_id, h.cells.escalation_memo) {
        Ok(v) => v
        Err(report) => {
          println("get_pretty_view_json eval read: \{report}")
          return "null"
        }
      }
      ToJson::to_json(h.editor.get_pretty_view()).stringify()
    }
    None => "null"
  }
}

///|
/// Compute incremental pretty-view patches for a lambda editor.
/// Returns a JSON array of ViewPatch objects, or "[]" if any protected read
/// fails.
#export_name("compute_pretty_patches_json")
pub fn compute_pretty_patches_json(handle : Int32) -> String raise Failure {
  match lambda_registry.get(handle) {
    Some(h) => {
      let _ = match
        coordinator.read_protected(h.editor_id, h.cells.parser_ast) {
        Ok(v) => v
        Err(report) => {
          println("compute_pretty_patches_json ast read: \{report}")
          return "[]"
        }
      }
      let _ = match
        coordinator.read_protected(h.editor_id, h.cells.escalation_memo) {
        Ok(v) => v
        Err(report) => {
          println("compute_pretty_patches_json eval read: \{report}")
          return "[]"
        }
      }
      let state = pretty_view_states.get_or_init(handle, () => {
        @editor.ViewUpdateState::ViewUpdateState()
      })
      let patches = state.compute_pretty_patches(h.editor)
      Json::array(patches.map(fn(p) { ToJson::to_json(p) })).stringify()
    }
    None => "[]"
  }
}
