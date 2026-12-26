///| Thin JS/DOM shell over headless `@jsx_session.Session`.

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
  Rendering(LiveSession)
  Closed
}

///|
/// Thin JS wrapper owning a headless `@jsx_session.Session[JsDomSink]`.
priv struct LiveSession {
  engine : @jsx_session.Session[JsDomSink]
}

///|
fn LiveSession::close(self : LiveSession) -> Unit {
  self.engine.sink().close()
}

///|
fn LiveSession::run_js(
  self : LiveSession,
  action : () -> ReadOnlyArray[@jsx_session.JsxDiagnostic] raise SessionError,
) -> @js.Any {
  try action() catch {
    err =>
      session_err_js(self.engine.revision(), self.engine.mounted_ids(), err)
  } noraise {
    diagnostics =>
      session_ok_js(
        self.engine.revision(),
        self.engine.mounted_ids(),
        diagnostics,
      )
  }
}

///|
fn with_open_session(
  session : JsxSession,
  action : (LiveSession) -> ReadOnlyArray[@jsx_session.JsxDiagnostic] raise SessionError,
) -> @js.Any {
  match session.state {
    Open(live) => {
      session.state = Rendering(live)
      defer (match session.state {
        Rendering(_) => session.state = Open(live)
        Closed => live.close()
        Open(_) => ()
      })
      live.run_js(() => action(live))
    }
    Rendering(live) =>
      session_err_js(
        live.engine.revision(),
        live.engine.mounted_ids(),
        RenderInProgress,
      )
    Closed => closed_session_error_js()
  }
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
    Open(live) | Rendering(live) => {
      result.set("closed", @js.any(false))
      result.set("revision", @js.any(live.engine.revision()))
      result.set("mountedIds", int32_array_to_js(live.engine.mounted_ids()))
    }
    Closed => result.set("closed", @js.any(true))
  }
  result
}

///|
fn create_session_error_js(err : SessionError) -> @js.Any {
  let (code, message, diagnostics) = err.parts()
  let res = api_error_js(code, message)
  if !diagnostics.is_empty() {
    res.set("diagnostics", diagnostics_to_js(diagnostics))
  }
  res
}

///|
fn closed_session_error_js() -> @js.Any {
  api_error_js("SessionClosed", "session is closed")
}

///|
fn LiveSession::render_source(
  self : LiveSession,
  next_source : String,
) -> ReadOnlyArray[@jsx_session.JsxDiagnostic] raise SessionError {
  let outcome = self.engine.render(next_source) catch {
    err => raise map_engine_error(err)
  }
  outcome.diagnostics
}

///|
fn LiveSession::commit_projected_tree(
  self : LiveSession,
  base_revision : Int32,
  projection : @canopy_core.ProjNode[@jsx_ast.JsxNode],
) -> ReadOnlyArray[@jsx_session.JsxDiagnostic] raise SessionError {
  let outcome = self.engine.commit_tree(projection, base_revision~) catch {
    err => raise map_engine_error(err)
  }
  outcome.diagnostics
}

///|
/// Create a session and perform its initial render. On failure, any partially
/// created DOM nodes are cleaned up via `errdefer` and `SessionError` is raised
/// without publishing session state.
fn create_live_session(
  source : String,
  container : @js.Any,
  policy~ : @jsx_session.Policy = @jsx_session.Policy(),
  mode~ : @jsx_session.VerificationMode = @jsx_session.Strict,
) -> (LiveSession, ReadOnlyArray[@jsx_session.JsxDiagnostic]) raise SessionError {
  let dom_sink = JsDomSink(container)
  errdefer dom_sink.close()
  let verifier = @jsx_session.Verifier(policy~)
  let engine = @jsx_session.Session(source, dom_sink, verifier~, mode~) catch {
    err => raise map_engine_error(err)
  }
  ({ engine, }, engine.diagnostics())
}

///|
#export_name("createSession")
pub fn create_session(options : @js.Any) -> @js.Any {
  try {
    if options.is_nullish() ||
      options.type_of() != "object" ||
      options.is_array() {
      raise InvalidOptions("createSession options must be a plain object")
    }
    let source_val = options.get("source")
    if source_val.is_nullish() || source_val.type_of() != "string" {
      raise InvalidOptions("option 'source' must be a string")
    }
    let container = options.get("container")
    if !is_dom_container(container) {
      raise InvalidOptions("option 'container' must be a DOM Element")
    }
    let policy = js_policy_to_table(options.get("policy"))
    let mode = js_mode_to_verification_mode(options.get("mode"))
    let source : String = source_val.cast()
    create_live_session(source, container, policy~, mode~)
  } catch {
    err => create_session_error_js(err)
  } noraise {
    (live, diagnostics) => {
      let session : JsxSession = { state: Open(live), }
      let envelope = session_ok_js(
        live.engine.revision(),
        live.engine.mounted_ids(),
        diagnostics,
      )
      envelope.set("session", session_handle_js(session))
      envelope
    }
  }
}

///|
fn render_session_js(session : JsxSession, source : @js.Any) -> @js.Any {
  with_open_session(session, live => {
    if source.is_nullish() || source.type_of() != "string" {
      raise InvalidOptions("source must be a string")
    }
    live.render_source(source.cast())
  })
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
  with_open_session(session, live => {
    guard parse_js_int32(base_revision_js) is Some(base_revision) else {
      raise InvalidOptions("baseRevision must be a 32-bit integer")
    }
    let projection = js_tree_to_projection(tree)
    live.commit_projected_tree(base_revision, projection)
  })
}

///|
/// Explicit, idempotent session close. If called re-entrantly while a render
/// is in progress, state transitions to `Closed` and DOM cleanup runs as soon
/// as the in-flight render unwinds.
fn close_session(session : JsxSession) -> Unit {
  match session.state {
    Open(live) => {
      session.state = Closed
      live.close()
    }
    Rendering(_) => session.state = Closed
    Closed => ()
  }
}
