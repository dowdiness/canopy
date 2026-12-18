///| Stateful JSX FFI sessions.

///|
/// Opaque handle to a stateful JSX rendering session.
/// Callers receive a method-bearing JS handle from `createSession` exposing
/// first-class JSX DOM operations (`render`, `commitTree`, `inspect`, `dispose`).
priv struct JsxSession {
  mut state : SessionState
}

///|
priv enum SessionState {
  Live(LiveSession)
  Disposed
}

///|
/// Owned state for an active session. Every session has a private incremental
/// parser, projection memos, and DOM element registry so sessions never share
/// internal NodeId mappings.
priv struct LiveSession {
  parser : @loom.Parser[@jsx_ast.JsxNode]
  proj_memo : @incr.Derived[@canopy_core.ProjNode[@jsx_ast.JsxNode]?]
  proj_watch : @incr.Watch[@canopy_core.ProjNode[@jsx_ast.JsxNode]?]
  diagnostics_watch : @incr.Watch[@loomcore.DiagnosticSet]
  registry : @js.Any
  root_id : String
  mut committed_source : String
  mut baseline : SessionBaseline
  mut mounted_ids : Array[Int32]
  mut last_proj : @canopy_core.ProjNode[@jsx_ast.JsxNode]?
  mut dry_run_model : @jsx_proj.DryRunModel
}

///|
priv enum SourceProjectionRead {
  Available(@canopy_core.ProjNode[@jsx_ast.JsxNode])
  Unavailable
  Failed
}

///|
fn session_handle_js(session : JsxSession) -> @js.Any {
  let handle = @js.object()
  handle.set(
    "render",
    @js.fn1((source : String) => render_session(session, source)),
  )
  handle.set(
    "commitTree",
    @js.fn2((base_revision : @js.Any, tree : @js.Any) => {
      commit_js_tree_to_session(session, base_revision, tree).to_js()
    }),
  )
  handle.set("inspect", @js.fn0(() => inspect_session_js(session)))
  handle.set("dispose", @js.fn0(() => dispose_session(session)))
  handle
}

///|
fn inspect_session_js(session : JsxSession) -> @js.Any {
  let result = @js.object()
  match session.state {
    Live(live) => {
      result.set("disposed", @js.any(false))
      result.set("revision", @js.any(live.baseline.revision))
      result.set(
        "mountedIds",
        @js.any(
          FixedArray::makei(live.mounted_ids.length(), i => {
            @js.any(live.mounted_ids[i].to_string())
          }),
        ),
      )
    }
    Disposed => result.set("disposed", @js.any(true))
  }
  result
}

///|
fn session_envelope_js(
  session : JsxSession?,
  result : JsxSessionResult,
) -> @js.Any {
  let envelope = @js.object()
  envelope.set("success", @js.any(result.success))
  match session {
    Some(value) => envelope.set("session", session_handle_js(value))
    None => envelope.set("session", @js.null_())
  }
  envelope.set("result", result.to_js())
  envelope
}

///|
fn disposed_session_result() -> JsxSessionResult {
  JsxSessionResult::err(
    0,
    [],
    [],
    "DisposedSession",
    "session has been disposed",
  )
}

///|
fn new_live_session(source : String, root_id : String) -> LiveSession raise {
  let parser = @loom.new_parser(
    allocate_jsx_source_id(),
    source,
    @jsx_ast.jsx_grammar,
  )
  let (proj_memo, registry_memo, source_map_memo) = @jsx_proj.build_jsx_projection_memos(
    parser,
  )
  source_map_memo.dispose()
  registry_memo.dispose()
  let proj_watch = proj_memo.watch()
  let diagnostics_watch = parser.diagnostics().watch()
  {
    parser,
    proj_memo,
    proj_watch,
    diagnostics_watch,
    registry: new_element_registry(),
    root_id,
    committed_source: source,
    baseline: SessionBaseline::initial(),
    mounted_ids: [],
    last_proj: None,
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
  let len = old.children.length().min(new.children.length())
  for i in 0..<len {
    if has_mount_boundary_transition(old.children[i], new.children[i]) {
      return true
    }
  }
  false
}

///|
/// Return the parser to the last DOM-committed source after a rejected source
/// render. Mounted truth remains in `last_proj`, so projection failure preserves
/// the baseline's existing dirty state.
fn restore_committed_source(session : LiveSession) -> Unit raise {
  session.parser.set_source(session.committed_source)
}

///|
fn apply_session_baseline_effect(
  session : LiveSession,
  effect : SessionBaselineEffect,
) -> Unit raise {
  match effect {
    NoEffect => ()
    RestoreCommittedSource => restore_committed_source(session)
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
fn finish_projection_failure(
  session : LiveSession,
  plan : RenderPlan,
  diagnostics : Array[String],
  code : String,
  message : String,
) -> JsxSessionResult raise {
  let (baseline, effect) = finish_render(plan, ProjectionFail)
  session.baseline = baseline
  apply_session_baseline_effect(session, effect)
  JsxSessionResult::err(
    session.baseline.revision,
    session.mounted_ids,
    diagnostics,
    code,
    message,
  )
}

///|
fn commit_projection(
  session : LiveSession,
  plan : RenderPlan,
  proj : @canopy_core.ProjNode[@jsx_ast.JsxNode],
  diagnostics : Array[String],
  source_to_commit : String?,
) -> JsxSessionResult raise {
  let existing = if plan.must_remount { [] } else { session.mounted_ids.copy() }
  let (patches, next_mounted_ids) = @jsx_proj.reconcile(proj, existing)
  let dry_run_base = if plan.must_remount {
    @jsx_proj.DryRunModel::empty()
  } else {
    session.dry_run_model
  }
  match dry_run_base.apply(patches) {
    Err(message) => {
      let (baseline, effect) = finish_render(plan, DryRunFail)
      session.baseline = baseline
      apply_session_baseline_effect(session, effect)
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
        apply_patches_with_registry(patches, session.root_id, session.registry) {
        Ok(_) => {
          let (baseline, effect) = finish_render(plan, Success)
          session.baseline = baseline
          apply_session_baseline_effect(session, effect)
          session.mounted_ids = next_mounted_ids
          session.last_proj = Some(proj)
          session.dry_run_model = dry_run_model
          match source_to_commit {
            Some(source) => session.committed_source = source
            None => ()
          }
          JsxSessionResult::ok(
            session.baseline.revision,
            session.mounted_ids,
            diagnostics,
          )
        }
        Err(message) => {
          let (baseline, effect) = finish_render(plan, DomFail)
          session.baseline = baseline
          apply_session_baseline_effect(session, effect)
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
fn dispose_live_session(session : LiveSession) -> Unit {
  clear_session_registry(session.registry)
  // Dependents must go first. The parser-owned views are then collectable
  // after the session references disappear.
  session.diagnostics_watch.dispose()
  session.proj_watch.dispose()
  session.proj_memo.dispose()
  session.parser.runtime().gc()
}

///|
fn read_source_projection(session : LiveSession) -> SourceProjectionRead {
  match session.proj_watch.read() {
    Ok(Some(proj)) => Available(proj)
    Ok(None) => Unavailable
    Err(_) => Failed
  }
}

///|
fn read_source_diagnostics(session : LiveSession) -> Array[String] {
  match session.diagnostics_watch.read() {
    Ok(diagnostics) => diagnostics.map(diagnostic => diagnostic.message())
    Err(_) => []
  }
}

///|
fn render_live_session_with_projection_read(
  session : LiveSession,
  source : String,
  update_source : Bool,
  projection_read_override? : SourceProjectionRead,
) -> JsxSessionResult raise {
  match begin_render(session.baseline) {
    Err(RevisionExhausted) => revision_exhausted_result(session)
    Ok(permit) => {
      if update_source {
        session.parser.set_source(source)
      }
      let diagnostics = read_source_diagnostics(session)
      let projection_read = match projection_read_override {
        Some(value) => value
        None => read_source_projection(session)
      }
      match projection_read {
        Available(proj) => {
          let transition = match session.last_proj {
            Some(old) => has_mount_boundary_transition(old, proj)
            None => false
          }
          let plan = plan_render(permit, Source, transition)
          commit_projection(session, plan, proj, diagnostics, Some(source))
        }
        Unavailable =>
          finish_projection_failure(
            session,
            plan_render(permit, Source, false),
            diagnostics,
            "ProjectionUnavailable",
            "projection produced no root",
          )
        Failed =>
          finish_projection_failure(
            session,
            plan_render(permit, Source, false),
            diagnostics,
            "ProjectionError",
            "projection evaluation failed",
          )
      }
    }
  }
}

///|
fn render_live_session(
  session : LiveSession,
  source : String,
  update_source : Bool,
) -> JsxSessionResult raise {
  render_live_session_with_projection_read(session, source, update_source)
}

///|
/// Create a session and perform its initial render. On failure, any partially
/// created DOM nodes are cleaned up and `{ success: false, session: null, result }`
/// is returned.
fn create_session_raw(
  source : String,
  root_id : String,
) -> (JsxSession?, JsxSessionResult) {
  let live = new_live_session(source, root_id) catch {
    Failure::Failure(_) =>
      return (
        None,
        JsxSessionResult::err(
          0,
          [],
          [],
          "ParserFailure",
          "parser session failed",
        ),
      )
    _ =>
      return (
        None,
        JsxSessionResult::err(
          0,
          [],
          [],
          "InternalFailure",
          "session construction failed",
        ),
      )
  }
  let result = render_live_session(live, source, false) catch {
    Failure::Failure(_) => {
      dispose_live_session(live)
      return (
        None,
        JsxSessionResult::err(
          0,
          [],
          [],
          "ParserFailure",
          "parser session failed",
        ),
      )
    }
    _ => {
      dispose_live_session(live)
      return (
        None,
        JsxSessionResult::err(
          0,
          [],
          [],
          "InternalFailure",
          "initial render failed",
        ),
      )
    }
  }
  if result.success {
    (Some({ state: Live(live), }), result)
  } else {
    dispose_live_session(live)
    (None, result)
  }
}

///|
#export_name("createSession")
pub fn create_session(source : String, root_id : String) -> @js.Any {
  let (session, result) = create_session_raw(source, root_id)
  session_envelope_js(session, result)
}

///|
/// Render a new source through a live session.
fn render_session(session : JsxSession, source : String) -> @js.Any {
  match session.state {
    Live(live) => {
      let result = render_live_session(live, source, true) catch {
        Failure::Failure(_) => {
          let revision = live.baseline.revision
          dispose_session(session)
          JsxSessionResult::err(
            revision,
            [],
            [],
            "ParserFailure",
            "parser session failed",
          )
        }
        _ => {
          let revision = live.baseline.revision
          dispose_session(session)
          JsxSessionResult::err(
            revision,
            [],
            [],
            "InternalFailure",
            "session render failed",
          )
        }
      }
      result.to_js()
    }
    Disposed => disposed_session_result().to_js()
  }
}

///|
/// Commit one typed projected JSX tree through the same dry-run and DOM commit
/// boundary as a regular JSX session render. The base revision is checked
/// before the parser or DOM is touched.
fn commit_projection_to_session(
  session : JsxSession,
  base_revision : Int32,
  projection : @canopy_core.ProjNode[@jsx_ast.JsxNode],
) -> JsxSessionResult {
  match session.state {
    Live(live) => {
      if live.baseline.revision != base_revision {
        return JsxSessionResult::err(
          live.baseline.revision,
          live.mounted_ids,
          [],
          "BaseRevisionMismatch",
          "candidate base revision does not match the session revision",
        )
      }
      match begin_render(live.baseline) {
        Err(RevisionExhausted) => revision_exhausted_result(live)
        Ok(permit) => {
          let plan = plan_render(permit, Projected, false)
          commit_projection(live, plan, projection, [], None) catch {
            Failure::Failure(_) => {
              let revision = live.baseline.revision
              dispose_session(session)
              JsxSessionResult::err(
                revision,
                [],
                [],
                "ParserFailure",
                "parser session failed",
              )
            }
            _ => {
              let revision = live.baseline.revision
              dispose_session(session)
              JsxSessionResult::err(
                revision,
                [],
                [],
                "InternalFailure",
                "candidate commit failed",
              )
            }
          }
        }
      }
    }
    Disposed => disposed_session_result()
  }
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
) -> JsxSessionResult {
  match session.state {
    Live(live) =>
      match parse_js_int32(base_revision_js) {
        None =>
          JsxSessionResult::err(
            live.baseline.revision,
            live.mounted_ids,
            [],
            "InvalidOptions",
            "baseRevision must be a 32-bit integer",
          )
        Some(base_revision) =>
          match js_tree_to_projection(tree) {
            Some(projection) =>
              commit_projection_to_session(session, base_revision, projection)
            None =>
              JsxSessionResult::err(
                live.baseline.revision,
                live.mounted_ids,
                [],
                "InvalidTree",
                "projected tree is invalid",
              )
          }
      }
    Disposed => disposed_session_result()
  }
}

///|
/// Explicit, idempotent session disposal.
fn dispose_session(session : JsxSession) -> Unit {
  match session.state {
    Live(live) => {
      session.state = Disposed
      dispose_live_session(live)
    }
    Disposed => ()
  }
}
