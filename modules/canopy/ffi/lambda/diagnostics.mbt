// Lambda editor diagnostics, AST export, sync export, and projection

///|
/// Get AST as DOT format with name resolution coloring
#export_name("get_ast_dot_resolved")
pub fn get_ast_dot_resolved(handle : Int32) -> String raise Failure {
  match lambda_registry.get(handle) {
    Some(h) => @lang_lambda.get_lambda_dot_resolved(h.editor)
    None => "digraph { }"
  }
}

///|
/// Get AST as pretty-printed string (expression + debug tree)
#export_name("get_ast_pretty")
pub fn get_ast_pretty(handle : Int32) -> String raise Failure {
  match lambda_registry.get(handle) {
    Some(h) => @lang_lambda.get_lambda_ast_pretty(h.editor)
    None => ""
  }
}

///|
/// Get parse errors as JSON array
#export_name("get_errors_json")
pub fn get_errors_json(handle : Int32) -> String raise Failure {
  match lambda_registry.get(handle) {
    Some(h) => Json(h.editor.get_errors()).stringify()
    None => "[]"
  }
}

///|
/// Get all diagnostics (parse errors + type errors + eval warnings) as JSON array.
/// Each entry: `{"level": "error"|"warning", "message": "...", "def_name"?: "..."}`.
/// `def_name` is present only on type-check diagnostics that originate inside a
/// named binding (e.g. `let f = y` → `def_name: "f"`); consumers should group,
/// filter, or badge by this field rather than parsing the message string.
#export_name("get_diagnostics_json")
pub fn get_diagnostics_json(handle : Int32) -> String raise Failure {
  match lambda_registry.get(handle) {
    Some(h) => {
      // Read every protected cell this accessor depends on up front; any
      // Err collapses the whole accessor to "[]". Partial diagnostics from a
      // coordinator-destroyed editor would be worse than empty, and
      // CellNotInProtectedSurface / CycleDetected are structural defects we
      // do not want to render as authoritative output.
      //
      // Empty-source guard: mirrors the suppression that lived in
      // `SyncEditor::get_errors` (editor/sync_editor_parser.mbt:108-110)
      // before this migration replaced that call. Reading
      // `parser_diagnostics.format()` directly on an empty doc could
      // surface spurious parser output that consumers (JS panel rendering)
      // were never previously exposed to.
      let parse_errors : Array[String] = if h.editor.get_text() == "" {
        []
      } else {
        match
          coordinator.read_protected(h.editor_id, h.cells.parser_diagnostics) {
          Ok(d) => d.format()
          Err(report) => {
            println("get_diagnostics_json parser read: \{report}")
            return "[]"
          }
        }
      }
      // Typecheck only meaningful if parsing succeeded; otherwise the AST
      // is incomplete and type errors would just be noise on top of the
      // parse error.
      let typecheck_diags = if parse_errors.is_empty() {
        match
          coordinator.read_protected(h.editor_id, h.cells.typecheck_output) {
          Ok(result) => result.all_diagnostics
          Err(report) => {
            println("get_diagnostics_json typecheck read: \{report}")
            return "[]"
          }
        }
      } else {
        []
      }
      let eval_results = match
        coordinator.read_protected(h.editor_id, h.cells.escalation_memo) {
        Ok(r) => r
        Err(report) => {
          println("get_diagnostics_json eval read: \{report}")
          return "[]"
        }
      }
      let diags : Array[Json] = []
      for msg in parse_errors {
        let m : Map[String, Json] = Map([])
        m["level"] = Json("error")
        m["message"] = Json(msg)
        diags.push(Json::object(m))
      }
      for diag in typecheck_diags {
        let m : Map[String, Json] = Map([])
        m["level"] = Json("error")
        m["message"] = Json(diag.message)
        match diag.def_name {
          Some(name) => m["def_name"] = Json(name)
          None => ()
        }
        diags.push(Json::object(m))
      }
      for result in eval_results {
        match result {
          @lang_lambda.EvalResult::Stuck(s) => {
            let m : Map[String, Json] = Map([])
            m["level"] = Json("warning")
            m["message"] = Json(s)
            diags.push(Json::object(m))
          }
          _ => continue
        }
      }
      Json::array(diags).stringify()
    }
    None => "[]"
  }
}

///|
/// Export all operations as a SyncMessage JSON string.
#export_name("export_all_json")
pub fn export_all_json(handle : Int32) -> String raise {
  match lambda_registry.get(handle) {
    Some(h) => h.editor.export_all().to_json_string()
    None => fail("invalid editor handle")
  }
}

///|
/// Export operations since a peer's version as a SyncMessage JSON string.
#export_name("export_since_json")
pub fn export_since_json(
  handle : Int32,
  peer_version_json : String,
) -> String raise {
  match lambda_registry.get(handle) {
    Some(h) => {
      let version = @text.Version::from_json_string(peer_version_json)
      h.editor.export_since(version).to_json_string()
    }
    None => fail("invalid editor handle")
  }
}

///|
/// Apply a SyncMessage received from a peer. An error can follow accepted
/// history; hosts must publish that history when the projection is available.
#export_name("apply_sync_json")
pub fn apply_sync_json(handle : Int32, sync_json : String) -> String {
  match lambda_registry.get(handle) {
    Some(h) => {
      let before_version = h.editor.get_version()
      try {
        let msg = @text.SyncMessage::from_json_string(sync_json)
        h.editor.apply_sync(msg)
        "ok"
      } catch {
        error =>
          Json::object({
            "error": Json::string(error.to_string()),
            "history_advanced": Json::boolean(
              h.editor.get_version() != before_version,
            ),
            "projection_available": Json::boolean(h.editor.is_parser_healthy()),
          }).stringify()
      }
    }
    None =>
      Json::object({
        "error": Json::string("invalid handle"),
        "history_advanced": Json::boolean(false),
        "projection_available": Json::boolean(false),
      }).stringify()
  }
}

///|
/// Get the current version as a JSON string.
#export_name("get_version_json")
pub fn get_version_json(handle : Int32) -> String raise {
  match lambda_registry.get(handle) {
    Some(h) => h.editor.get_version().to_json_string()
    None => fail("invalid editor handle")
  }
}

///|
/// Get the ProjNode tree as JSON string.
/// Returns "null" if no projection is available or the protected read fails.
#export_name("get_proj_node_json")
pub fn get_proj_node_json(handle : Int32) -> String {
  match lambda_registry.get(handle) {
    Some(h) =>
      match coordinator.read_protected(h.editor_id, h.cells.cached_proj_node) {
        Ok(Some(proj)) => ToJson::to_json(proj).stringify()
        Ok(None) => "null"
        Err(report) => {
          println("get_proj_node_json: \{report}")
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
#export_name("get_source_map_json")
pub fn get_source_map_json(handle : Int32) -> String {
  match lambda_registry.get(handle) {
    Some(h) =>
      match coordinator.read_protected(h.editor_id, h.cells.source_map_memo) {
        Ok(sm) => ToJson::to_json(sm).stringify()
        Err(report) => {
          println("get_source_map_json: \{report}")
          "[]"
        }
      }
    None => "[]"
  }
}
