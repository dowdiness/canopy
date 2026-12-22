///| Stateful JSX FFI sessions.

///|
/// Opaque handle to a stateful JSX rendering session.
/// Callers receive a method-bearing JS handle from `createSession` exposing
/// first-class JSX DOM operations (`render`, `commitTree`, `inspect`, `close`).
priv struct JsxSession {
  mut state : SessionState
}

///|
priv enum SessionState {
  Open(LiveSession)
  Closed
}

///|
/// Owned state for an active session. Every session has a private incremental
/// parser and DOM element registry so sessions never share internal NodeId
/// mappings. Source renders evaluate candidates via `Parser::preview_changes`
/// and commit `Parser::apply_changes` only after DOM application succeeds, so
/// `parser.snapshot().source` is always the last DOM-committed source.
priv struct LiveSession {
  parser : @loom.Parser
  registry : @js.Any
  container : @js.Any
  mut baseline : SessionBaseline
  mut mounted_ids : Array[Int32]
  mut last_proj : @canopy_core.ProjNode[@jsx_ast.JsxNode]?
  mut next_node_id : Int32
  mut dry_run_model : @jsx_proj.DryRunModel
}

///|
fn session_handle_js(session : JsxSession) -> @js.Any {
  let handle = @js.object()
  handle.set(
    "render",
    @js.fn1((source : @js.Any) => render_session_js(session, source)),
  )
  handle.set(
    "commitTree",
    @js.fn2((base_revision : @js.Any, tree : @js.Any) => {
      commit_js_tree_to_session(session, base_revision, tree)
    }),
  )
  handle.set("inspect", @js.fn0(() => inspect_session_js(session)))
  handle.set("close", @js.fn0(() => close_session(session)))
  handle
}

///|
fn inspect_session_js(session : JsxSession) -> @js.Any {
  let result = @js.object()
  match session.state {
    Open(live) => {
      result.set("closed", @js.any(false))
      result.set("revision", @js.any(live.baseline.revision))
      result.set("mountedIds", int32_array_to_js(live.mounted_ids))
    }
    Closed => result.set("closed", @js.any(true))
  }
  result
}

///|
fn created_session_js(
  session : JsxSession,
  result : JsxSessionResult,
) -> @js.Any {
  let envelope = result.to_js()
  envelope.set("session", session_handle_js(session))
  envelope
}

///|
fn create_session_error_js(
  code : String,
  message : String,
  diagnostics : Array[String],
) -> @js.Any {
  let res = api_error_js(code, message)
  if !diagnostics.is_empty() {
    res.set("diagnostics", string_array_to_js(diagnostics))
  }
  res
}

///|
fn closed_session_error_js() -> @js.Any {
  api_error_js("SessionClosed", "session is closed")
}

///|
fn new_live_session(source : String, container : @js.Any) -> LiveSession {
  let parser = @loom.Parser(
    source,
    @jsx_ast.jsx_language,
    source_id=allocate_jsx_source_id(),
  )
  {
    parser,
    registry: new_element_registry(),
    container,
    baseline: SessionBaseline::initial(),
    mounted_ids: [],
    last_proj: None,
    next_node_id: 0,
    dry_run_model: @jsx_proj.DryRunModel::empty(),
  }
}

///|
fn has_mount_boundary_transition(
  old : @canopy_core.ProjNode[@jsx_ast.JsxNode],
  new : @canopy_core.ProjNode[@jsx_ast.JsxNode],
) -> Bool {
  match (old.kind, new.kind) {
    (
      @jsx_ast.JsxNode::Element(tag=old_tag, ..),
      @jsx_ast.JsxNode::Element(tag=new_tag, ..),
    ) => if old_tag != new_tag { return true }
    _ => ()
  }
  for xs = old.children[:], ys = new.children[:] {
    match (xs, ys) {
      ([x, .. x_tail], [y, .. y_tail]) =>
        if has_mount_boundary_transition(x, y) {
          break true
        } else {
          continue x_tail, y_tail
        }
      _ => break false
    }
  }
}

///|
fn revision_exhausted_result(session : LiveSession) -> JsxSessionResult {
  JsxSessionResult::err(
    session.baseline.revision,
    session.mounted_ids,
    [],
    "RevisionExhausted",
    "session revision is exhausted",
  )
}

///|
fn diagnostic_messages(diagnostics : @loom.DiagnosticSet) -> Array[String] {
  diagnostics.iter().map(diagnostic => diagnostic.message).collect()
}

///|
fn commit_projection(
  session : LiveSession,
  plan : RenderPlan,
  proj : @canopy_core.ProjNode[@jsx_ast.JsxNode],
  diagnostics : Array[String],
  pending_source_commit : (@text_change.ChangeSet?, Int32)?,
) -> JsxSessionResult {
  let existing = if plan.must_remount { [] } else { session.mounted_ids.copy() }
  let (patches, next_mounted_ids) = @jsx_proj.reconcile(proj, existing)
  let dry_run_base = if plan.must_remount {
    @jsx_proj.DryRunModel::empty()
  } else {
    session.dry_run_model
  }
  match dry_run_base.apply(patches) {
    Err(message) => {
      session.baseline = finish_render(plan, DryRunFail)
      JsxSessionResult::err(
        session.baseline.revision,
        session.mounted_ids,
        diagnostics,
        "DryRunError",
        message,
      )
    }
    Ok(dry_run_model) => {
      if plan.must_remount {
        clear_element_registry(session.registry)
      }
      match
        apply_patches_with_registry(
          patches,
          session.container,
          session.registry,
        ) {
        Ok(_) => {
          match pending_source_commit {
            Some((Some(changes), next_node_id)) => {
              ignore(session.parser.apply_changes(changes)) catch {
                @loom.SourceMismatch =>
                  abort("previewed changes no longer match live parser")
              }
              session.next_node_id = next_node_id
            }
            Some((None, next_node_id)) => session.next_node_id = next_node_id
            None => ()
          }
          session.baseline = finish_render(plan, Success)
          session.mounted_ids = next_mounted_ids
          session.last_proj = Some(proj)
          session.dry_run_model = dry_run_model
          JsxSessionResult::ok(
            session.baseline.revision,
            session.mounted_ids,
            diagnostics,
          )
        }
        Err(message) => {
          session.baseline = finish_render(plan, DomFail)
          JsxSessionResult::err(
            session.baseline.revision,
            session.mounted_ids,
            diagnostics,
            "DomApplyError",
            message,
          )
        }
      }
    }
  }
}

///|
fn close_live_session(session : LiveSession) -> Unit {
  clear_element_registry(session.registry)
}

///|
fn render_live_session(
  session : LiveSession,
  source : String,
  update_source : Bool,
) -> JsxSessionResult {
  guard begin_render(session.baseline) is Some(permit) else {
    return revision_exhausted_result(session)
  }
  let (syntax, diagnostics, pending_changes) = if update_source {
    let old_length = session.parser.snapshot().source.length()
    let changes = @text_change.ChangeSet::replace_all(old_length~, text=source) catch {
      err =>
        return JsxSessionResult::err(
          session.baseline.revision,
          session.mounted_ids,
          [],
          "InvalidOptions",
          "invalid source text: \{err}",
        )
    }
    let preview = session.parser.preview_changes(changes) catch {
      @loom.SourceMismatch =>
        return JsxSessionResult::err(
          session.baseline.revision,
          session.mounted_ids,
          [],
          "SourceMismatch",
          "live parser source diverged during preview",
        )
    }
    (preview.syntax, diagnostic_messages(preview.diagnostics), Some(changes))
  } else {
    let snapshot = session.parser.snapshot()
    (snapshot.syntax, diagnostic_messages(snapshot.diagnostics), None)
  }
  let (proj, next_node_id) = @jsx_proj.project_jsx_syntax(
    syntax,
    session.last_proj,
    session.next_node_id,
  )
  let transition = match session.last_proj {
    Some(old) => has_mount_boundary_transition(old, proj)
    None => false
  }
  let plan = plan_render(permit, Source, transition)
  commit_projection(
    session,
    plan,
    proj,
    diagnostics,
    Some((pending_changes, next_node_id)),
  )
}

///|
/// Create a session and perform its initial render. On failure, any partially
/// created DOM nodes are cleaned up and `Err((code, message, diagnostics))` is
/// returned without synthetic session state.
fn create_session_raw(
  source : String,
  container : @js.Any,
) -> Result[(JsxSession, JsxSessionResult), (String, String, Array[String])] {
  let live = new_live_session(source, container)
  let result = render_live_session(live, source, false)
  match result {
    Ok(..) => Ok(({ state: Open(live), }, result))
    Err(diagnostics~, error~, ..) => {
      close_live_session(live)
      Err((error.code, error.message, diagnostics))
    }
  }
}

///|
#export_name("createSession")
pub fn create_session(options : @js.Any) -> @js.Any {
  if options.is_nullish() || options.type_of() != "object" || options.is_array() {
    return api_error_js(
      "InvalidOptions", "createSession options must be a plain object",
    )
  }
  let source_val = options.get("source")
  if source_val.is_nullish() || source_val.type_of() != "string" {
    return api_error_js("InvalidOptions", "option 'source' must be a string")
  }
  let container = options.get("container")
  if !is_dom_container(container) {
    return api_error_js(
      "InvalidOptions", "option 'container' must be a DOM Element",
    )
  }
  let source : String = source_val.cast()
  match create_session_raw(source, container) {
    Ok((session, result)) => created_session_js(session, result)
    Err((code, message, diagnostics)) =>
      create_session_error_js(code, message, diagnostics)
  }
}

///|
/// Render a new source through a live session.
fn render_session(session : JsxSession, source : String) -> @js.Any {
  match session.state {
    Open(live) => render_live_session(live, source, true).to_js()
    Closed => closed_session_error_js()
  }
}

///|
fn render_session_js(session : JsxSession, source : @js.Any) -> @js.Any {
  match session.state {
    Open(live) => {
      if source.is_nullish() || source.type_of() != "string" {
        return JsxSessionResult::err(
          live.baseline.revision,
          live.mounted_ids,
          [],
          "InvalidOptions",
          "source must be a string",
        ).to_js()
      }
      render_session(session, source.cast())
    }
    Closed => closed_session_error_js()
  }
}

///|
/// Commit one typed projected JSX tree through the same dry-run and DOM commit
/// boundary as a regular JSX session render. The base revision is checked
/// before the parser or DOM is touched.
fn commit_live_projection(
  _session : JsxSession,
  live : LiveSession,
  base_revision : Int32,
  projection : @canopy_core.ProjNode[@jsx_ast.JsxNode],
) -> JsxSessionResult {
  if live.baseline.revision != base_revision {
    return JsxSessionResult::err(
      live.baseline.revision,
      live.mounted_ids,
      [],
      "BaseRevisionMismatch",
      "candidate base revision does not match the session revision",
    )
  }
  guard begin_render(live.baseline) is Some(permit) else {
    return revision_exhausted_result(live)
  }
  let plan = plan_render(permit, Projected, false)
  commit_projection(live, plan, projection, [], None)
}

///|
fn parse_js_int32(value : @js.Any) -> Int32? {
  if value.is_nullish() || value.type_of() != "number" {
    return None
  }
  let num : Double = value.cast()
  if num != num.trunc() || num < -2147483648.0 || num > 2147483647.0 {
    return None
  }
  Some(num.to_int())
}

///|
fn commit_js_tree_to_session(
  session : JsxSession,
  base_revision_js : @js.Any,
  tree : @js.Any,
) -> @js.Any {
  match session.state {
    Open(live) =>
      match parse_js_int32(base_revision_js) {
        None =>
          JsxSessionResult::err(
            live.baseline.revision,
            live.mounted_ids,
            [],
            "InvalidOptions",
            "baseRevision must be a 32-bit integer",
          ).to_js()
        Some(base_revision) =>
          match js_tree_to_projection(tree) {
            Ok(projection) =>
              commit_live_projection(session, live, base_revision, projection).to_js()
            Err(message) =>
              JsxSessionResult::err(
                live.baseline.revision,
                live.mounted_ids,
                [],
                "InvalidTree",
                message,
              ).to_js()
          }
      }
    Closed => closed_session_error_js()
  }
}

///|
/// Explicit, idempotent session close.
fn close_session(session : JsxSession) -> Unit {
  match session.state {
    Open(live) => {
      session.state = Closed
      close_live_session(live)
    }
    Closed => ()
  }
}
