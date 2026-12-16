// FFI surface for the JSON editor: lifecycle, text I/O, diagnostics, and
// view patches. Editor construction funnels through `assemble_json_handle`
// so the FFI ctor shares one `@incr.Runtime`, one atomic registration
// boundary, and one destroy gateway with the workspace coordinator. See
// docs/superpowers/specs/2026-05-25-p0b-phase1b-ws2-design.md §5.
// Structural edits live in edit.mbt.

///|
priv struct JsonHandle {
  editor : @editor.SyncEditor[@djson.JsonValue]
  editor_id : @workspace.EditorId
  cells : JsonProtectedCells
  edit_log : @queue.Queue[JsonEditLogEntry]
}

///|
/// Process-global coordinator for the JSON FFI bundle. Per-language (not
/// shared with Lambda/Markdown) — see spec §4 for the JS-bundle empirical
/// justification.
let coordinator : @workspace.Coordinator = @workspace.Coordinator::new()

///|
/// Generic handle/view-state bookkeeping shared with the other language FFI
/// packages via `ffi/host`. Keyed by the exported integer handle.
let json_registry : @host.HostRegistry[JsonHandle] = @host.HostRegistry::HostRegistry()

// ── Lifecycle ────────────────────────────────────────────────────────────

///|
/// Build a JSON editor on the shared runtime, then atomically register its
/// protected cells with the coordinator. Returns the freshly-allocated
/// `EditorId`, or `EditorId(-1)` when construction fails. A failed
/// construction leaves `json_registry` untouched
/// (atomic-boundary observation, spec §3.6).
fn assemble_json_handle(agent_id : String) -> @workspace.EditorId raise {
  let editor = @json_companion.new_json_editor(
    agent_id,
    parent_runtime=coordinator.runtime(),
  ) catch {
    Failure::Failure(_) as failure => raise failure
    @text.TextError::EmptyReplicaId => return @workspace.EditorId(-1)
    @text.TextError::InvalidPosition(..) => return @workspace.EditorId(-1)
    @text.TextError::InvalidText(..) => return @workspace.EditorId(-1)
    @text.TextError::InvalidRange(..) => return @workspace.EditorId(-1)
    @text.TextError::SyncFailed(_) => return @workspace.EditorId(-1)
    @text.TextError::VersionNotFound => return @workspace.EditorId(-1)
    @text.TextError::Internal(..) => return @workspace.EditorId(-1)
    error => raise error
  }
  let cells = JsonProtectedCells::JsonProtectedCells(editor)
  let editor_id = coordinator.register_editor(
    agent_id,
    cells.to_protected_reads(),
  )
  json_registry.insert(editor_id.0, {
    editor,
    editor_id,
    cells,
    edit_log: @queue.Queue::Queue([]),
  })
  editor_id
}

///|
/// Create a new JSON SyncEditor instance.
/// Returns a unique handle, or `-1` when `agent_id` is invalid.
#export_name("create_json_editor")
pub fn create_json_editor(agent_id : String) -> Int32 raise {
  assemble_json_handle(agent_id).0
}

///|
/// Destroy a JSON editor and free its resources. The coordinator gateway
/// refuses if workspace deps still reference the editor; in that case the
/// FFI-side bookkeeping (registry handle entry, view-state entry) is
/// intentionally left intact so reads of cached state remain valid.
#export_name("try_destroy_json_editor")
pub fn try_destroy_json_editor(handle : Int32) -> Bool {
  let h = match json_registry.get(handle) {
    Some(v) => v
    None => return true
  }
  json_registry.destroy(coordinator, h.editor_id, "destroy_json_editor")
}

///|
#export_name("destroy_json_editor")
pub fn destroy_json_editor(handle : Int32) -> Unit {
  ignore(try_destroy_json_editor(handle))
}

///|
/// Get current text content of the JSON editor.
#export_name("json_get_text")
pub fn json_get_text(handle : Int32) -> String raise Failure {
  match json_registry.get(handle) {
    Some(h) => h.editor.get_text()
    None => ""
  }
}

///|
/// Set text content directly (replaces entire JSON document).
#export_name("json_set_text")
pub fn json_set_text(handle : Int32, new_text : String) -> Unit raise {
  match json_registry.get(handle) {
    Some(h) => h.editor.set_text(new_text)
    None => ()
  }
}

// ── Diagnostics ──────────────────────────────────────────────────────────

///|
/// Get parse errors as JSON array of strings. Reads
/// `parser_diagnostics` through the coordinator's protected surface; on
/// Err collapses to "[]". Mirrors `SyncEditor::get_errors` empty-doc
/// short-circuit (`editor/sync_editor_parser.mbt:107-110`) at the FFI
/// boundary — pre-migration, that suppression lived inside the unmigrated
/// `ed.get_errors()` call. Without this guard the migration would surface
/// spurious empty-doc parser diagnostics that consumers were never
/// previously exposed to (Codex round-2 #1).
#export_name("json_get_errors")
pub fn json_get_errors(handle : Int32) -> String raise Failure {
  let h = match json_registry.get(handle) {
    Some(v) => v
    None => return "[]"
  }
  if h.editor.get_text() == "" {
    return "[]"
  }
  match coordinator.read_protected(h.editor_id, h.cells.parser_diagnostics) {
    Ok(d) => Json(d.format()).stringify()
    Err(report) => {
      println("json_get_errors parser read: \{report}")
      "[]"
    }
  }
}

///|
/// Get the ProjNode tree as JSON string.
/// Returns "null" if no projection is available or the protected read fails.
#export_name("json_get_proj_node_json")
pub fn json_get_proj_node_json(handle : Int32) -> String {
  match json_registry.get(handle) {
    Some(h) =>
      match coordinator.read_protected(h.editor_id, h.cells.cached_proj_node) {
        Ok(Some(proj)) => ToJson::to_json(proj).stringify()
        Ok(None) => "null"
        Err(report) => {
          println("json_get_proj_node_json proj read: \{report}")
          "null"
        }
      }
    None => "null"
  }
}

///|
/// Get the SourceMap as JSON string.
/// Returns an array of {node_id, start, end} entries, or "[]" if the
/// protected read fails.
#export_name("json_get_source_map_json")
pub fn json_get_source_map_json(handle : Int32) -> String {
  match json_registry.get(handle) {
    Some(h) =>
      match coordinator.read_protected(h.editor_id, h.cells.source_map_memo) {
        Ok(sm) => ToJson::to_json(sm).stringify()
        Err(report) => {
          println("json_get_source_map_json source_map read: \{report}")
          "[]"
        }
      }
    None => "[]"
  }
}

// ── View patches ─────────────────────────────────────────────────────────

///|
/// Get the ViewNode tree as JSON for a JSON editor.
/// Returns "null" if no projection is available or any protected read fails.
#export_name("json_get_view_tree_json")
pub fn json_get_view_tree_json(handle : Int32) -> String raise Failure {
  match json_registry.get(handle) {
    Some(h) => {
      let _ = match
        coordinator.read_protected(h.editor_id, h.cells.cached_proj_node) {
        Ok(v) => v
        Err(report) => {
          println("json_get_view_tree_json proj read: \{report}")
          return "null"
        }
      }
      let _ = match
        coordinator.read_protected(h.editor_id, h.cells.source_map_memo) {
        Ok(v) => v
        Err(report) => {
          println("json_get_view_tree_json source_map read: \{report}")
          return "null"
        }
      }
      let _ = match
        coordinator.read_protected(h.editor_id, h.cells.parser_source) {
        Ok(v) => v
        Err(report) => {
          println("json_get_view_tree_json source read: \{report}")
          return "null"
        }
      }
      match h.editor.get_view_tree() {
        Some(view_node) => ToJson::to_json(view_node).stringify()
        None => "null"
      }
    }
    None => "null"
  }
}

///|
/// Compute incremental view patches for a JSON editor.
/// Returns a JSON array of ViewPatch objects, or "[]" if any protected read
/// fails.
#export_name("json_compute_view_patches_json")
pub fn json_compute_view_patches_json(handle : Int32) -> String raise Failure {
  match json_registry.get(handle) {
    Some(h) => {
      let _ = match
        coordinator.read_protected(h.editor_id, h.cells.cached_proj_node) {
        Ok(v) => v
        Err(report) => {
          println("json_compute_view_patches_json proj read: \{report}")
          return "[]"
        }
      }
      let _ = match
        coordinator.read_protected(h.editor_id, h.cells.source_map_memo) {
        Ok(v) => v
        Err(report) => {
          println("json_compute_view_patches_json source_map read: \{report}")
          return "[]"
        }
      }
      let _ = match
        coordinator.read_protected(h.editor_id, h.cells.parser_source) {
        Ok(v) => v
        Err(report) => {
          println("json_compute_view_patches_json source read: \{report}")
          return "[]"
        }
      }
      let _ = match
        coordinator.read_protected(h.editor_id, h.cells.parser_diagnostics) {
        Ok(v) => v
        Err(report) => {
          println("json_compute_view_patches_json diagnostics read: \{report}")
          return "[]"
        }
      }
      let state = json_registry.view_state(handle)
      let patches = state.compute_view_patches(h.editor)
      Json::array(patches.map(fn(p) { ToJson::to_json(p) })).stringify()
    }
    None => "[]"
  }
}

// ── Role spans ──────────────────────────────────────────────────────────

///| Get parser role spans for the current JSON document as a JSON array of

///|
/// {start, end, role} objects. Read from the reactive protected cell.
#export_name("json_get_role_spans_json")
pub fn json_get_role_spans_json(handle : Int32) -> String {
  guard json_registry.get(handle) is Some(h) else { return "[]" }
  match coordinator.read_protected(h.editor_id, h.cells.parser_role_spans) {
    Ok(exports) => Json::array(exports.map(s => s.to_json())).stringify()
    Err(report) => {
      println("json_get_role_spans_json cell read: \{report}")
      "[]"
    }
  }
}
