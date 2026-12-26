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
  Rendering(LiveSession)
  Closed
}

///|
/// Owned state for an active session. Every session has a private incremental
/// parser and DOM element registry so sessions never share internal NodeId
/// mappings. Source renders stage candidates via `Parser::draft_changes`
/// and promote `Draft::commit` only after DOM application succeeds, so
/// `parser.snapshot().source` is always the last DOM-committed source.
priv struct LiveSession {
  parser : @loom.Parser
  registry : @js.Any
  container : @js.Any
  mut baseline : SessionBaseline
  mut mounted_ids : Array[Int32]
  mut last_source_proj : @canopy_core.ProjNode[@jsx_ast.JsxNode]?
  mut next_node_id : Int32
  mut dry_run_model : @jsx_proj.DryRunModel
}

///|
fn LiveSession::new(source : String, container : @js.Any) -> LiveSession {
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
    last_source_proj: None,
    next_node_id: 0,
    dry_run_model: @jsx_proj.DryRunModel::empty(),
  }
}

///|
fn LiveSession::close(self : LiveSession) -> Unit {
  clear_element_registry(self.registry)
}

///|
fn LiveSession::run_js(
  self : LiveSession,
  action : () -> Array[String] raise SessionError,
) -> @js.Any {
  try action() catch {
    err => session_err_js(self.baseline.revision, self.mounted_ids, err)
  } noraise {
    diagnostics =>
      session_ok_js(self.baseline.revision, self.mounted_ids, diagnostics)
  }
}

///|
fn with_open_session(
  session : JsxSession,
  action : (LiveSession) -> Array[String] raise SessionError,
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
      session_err_js(live.baseline.revision, live.mounted_ids, RenderInProgress)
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
      result.set("revision", @js.any(live.baseline.revision))
      result.set("mountedIds", int32_array_to_js(live.mounted_ids))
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
    res.set("diagnostics", string_array_to_js(diagnostics))
  }
  res
}

///|
fn closed_session_error_js() -> @js.Any {
  api_error_js("SessionClosed", "session is closed")
}

///|
fn has_mount_boundary_transition(
  old : @canopy_core.ProjNode[@jsx_ast.JsxNode],
  new : @canopy_core.ProjNode[@jsx_ast.JsxNode],
) -> Bool {
  if (old.kind, new.kind)
    is (Element(tag=old_tag, ..), Element(tag=new_tag, ..)) &&
    old_tag != new_tag {
    return true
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
fn diagnostic_messages(diagnostics : @loom.DiagnosticSet) -> Array[String] {
  diagnostics.iter().map(diagnostic => diagnostic.message).collect()
}

///|
fn is_high_surrogate(cu : UInt16) -> Bool {
  cu >= 0xD800 && cu <= 0xDBFF
}

///|
fn is_low_surrogate(cu : UInt16) -> Bool {
  cu >= 0xDC00 && cu <= 0xDFFF
}

///|
fn is_surrogate_pair_split(s : String, idx : Int32) -> Bool {
  idx > 0 &&
  idx < s.length() &&
  is_high_surrogate(s.code_unit_at(idx - 1)) &&
  is_low_surrogate(s.code_unit_at(idx))
}

///|
fn common_prefix_length(a : String, b : String, limit : Int32) -> Int32 {
  for matched = 0, upper = limit; matched < upper; {
    let candidate = matched + (upper - matched + 1) / 2
    if a.unsafe_substring(start=matched, end=candidate) ==
      b.unsafe_substring(start=matched, end=candidate) {
      continue candidate, upper
    }
    continue matched, candidate - 1
  } nobreak {
    matched
  }
}

///|
fn common_suffix_length(a : String, b : String, limit : Int32) -> Int32 {
  let a_len = a.length()
  let b_len = b.length()
  for matched = 0, upper = limit; matched < upper; {
    let candidate = matched + (upper - matched + 1) / 2
    if a.unsafe_substring(start=a_len - candidate, end=a_len - matched) ==
      b.unsafe_substring(start=b_len - candidate, end=b_len - matched) {
      continue candidate, upper
    }
    continue matched, candidate - 1
  } nobreak {
    matched
  }
}

///|
/// Computes a minimal single-range UTF-16-safe `ChangeSet` from `old_source`
/// to `next_source`. Uses `unsafe_substring` so unpaired surrogates in
/// `next_source` are rejected by `@text_change.ChangeSet::replace`.
fn minimal_change_set(
  old_source : String,
  next_source : String,
) -> @text_change.ChangeSet raise @text_change.ChangeError {
  let old_len = old_source.length()
  let next_len = next_source.length()
  if old_source == next_source {
    return @text_change.ChangeSet::empty(old_len)
  }
  if old_len == 0 || next_len == 0 {
    return @text_change.ChangeSet::replace_all(
      old_length=old_len,
      text=next_source,
    )
  }
  let shared = if old_len < next_len { old_len } else { next_len }
  let mut prefix = common_prefix_length(old_source, next_source, shared)
  if is_surrogate_pair_split(old_source, prefix) ||
    is_surrogate_pair_split(next_source, prefix) {
    prefix -= 1
  }
  let mut suffix = common_suffix_length(
    old_source,
    next_source,
    shared - prefix,
  )
  if is_surrogate_pair_split(old_source, old_len - suffix) ||
    is_surrogate_pair_split(next_source, next_len - suffix) {
    suffix -= 1
  }
  let old_end = old_len - suffix
  let next_end = next_len - suffix
  let text = next_source.unsafe_substring(start=prefix, end=next_end)
  @text_change.ChangeSet::replace(
    old_length=old_len,
    start=prefix,
    end=old_end,
    text~,
  )
}

///|
fn LiveSession::commit_source(
  self : LiveSession,
  permit : RenderPermit,
  proj : @canopy_core.ProjNode[@jsx_ast.JsxNode],
  diagnostics : @loom.DiagnosticSet,
  on_commit : () -> Unit,
) -> Array[String] raise SessionError {
  let transition = self.last_source_proj is Some(old) &&
    has_mount_boundary_transition(old, proj)
  self.commit_projection(
    permit,
    proj,
    diagnostic_messages(diagnostics),
    Source,
    on_commit,
    structural_transition=transition,
  )
}

///|
fn LiveSession::commit_projection(
  self : LiveSession,
  permit : RenderPermit,
  proj : @canopy_core.ProjNode[@jsx_ast.JsxNode],
  diagnostics : Array[String],
  kind : RenderKind,
  on_commit : () -> Unit,
  structural_transition~ : Bool = false,
) -> Array[String] raise SessionError {
  let plan = permit.plan(kind, structural_transition~)
  errdefer {
    self.baseline = plan.fail()
  }
  let existing = if plan.must_remount { [] } else { self.mounted_ids.copy() }
  let (patches, next_mounted_ids) = @jsx_proj.reconcile(proj, existing)
  let dry_run_base = if plan.must_remount {
    @jsx_proj.DryRunModel::empty()
  } else {
    self.dry_run_model
  }
  let dry_run_model = match dry_run_base.apply(patches) {
    Ok(model) => model
    Err(message) => raise DryRunError(message~, diagnostics~)
  }
  apply_patches_with_registry(
    patches,
    self.container,
    self.registry,
    remount=plan.must_remount,
  ) catch {
    DomApplyFailure(message) => raise DomApplyError(message~, diagnostics~)
  }
  on_commit()
  self.baseline = plan.commit()
  self.mounted_ids = next_mounted_ids
  self.dry_run_model = dry_run_model
  diagnostics
}

///|
fn LiveSession::render_initial(
  self : LiveSession,
) -> Array[String] raise SessionError {
  guard self.baseline.begin_render() is Some(permit) else {
    raise RevisionExhausted
  }
  let snapshot = self.parser.snapshot()
  let (proj, next_node_id) = @jsx_proj.project_jsx_syntax(
    snapshot.syntax,
    prev?=self.last_source_proj,
    next_id=self.next_node_id,
  )
  self.commit_source(permit, proj, snapshot.diagnostics, () => {
    self.next_node_id = next_node_id
    self.last_source_proj = Some(proj)
  })
}

///|
fn LiveSession::render_source(
  self : LiveSession,
  next_source : String,
) -> Array[String] raise SessionError {
  guard self.baseline.begin_render() is Some(permit) else {
    raise RevisionExhausted
  }
  let old_source = self.parser.snapshot().source
  let changes = minimal_change_set(old_source, next_source) catch {
    err => raise InvalidOptions("invalid source text: \{err}")
  }
  let draft = self.parser.draft_changes(changes) catch {
    @loom.SourceMismatch => raise SourceMismatch
  }
  let (proj, next_node_id) = @jsx_proj.project_jsx_syntax(
    draft.syntax,
    prev?=self.last_source_proj,
    next_id=self.next_node_id,
  )
  self.commit_source(permit, proj, draft.diagnostics, () => {
    ignore(try! draft.commit())
    self.next_node_id = next_node_id
    self.last_source_proj = Some(proj)
  })
}

///|
/// Create a session and perform its initial render. On failure, any partially
/// created DOM nodes are cleaned up via `errdefer` and `SessionError` is raised
/// without publishing session state.
fn create_live_session(
  source : String,
  container : @js.Any,
) -> (LiveSession, Array[String]) raise SessionError {
  let live = LiveSession::new(source, container)
  errdefer live.close()
  let diagnostics = live.render_initial()
  (live, diagnostics)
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
    let source : String = source_val.cast()
    create_live_session(source, container)
  } catch {
    err => create_session_error_js(err)
  } noraise {
    (live, diagnostics) => {
      let session : JsxSession = { state: Open(live), }
      let envelope = session_ok_js(
        live.baseline.revision,
        live.mounted_ids,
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
/// Commit one typed projected JSX tree through the same dry-run and DOM commit
/// boundary as a regular JSX session render. The base revision is checked
/// before the parser or DOM is touched.
fn LiveSession::commit_projected_tree(
  self : LiveSession,
  base_revision : Int32,
  projection : @canopy_core.ProjNode[@jsx_ast.JsxNode],
) -> Array[String] raise SessionError {
  guard self.baseline.revision == base_revision else {
    raise BaseRevisionMismatch
  }
  guard self.baseline.begin_render() is Some(permit) else {
    raise RevisionExhausted
  }
  self.commit_projection(permit, projection, [], Projected, () => {
    self.last_source_proj = None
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
