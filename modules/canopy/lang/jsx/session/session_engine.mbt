///| Unified headless JSX Session parameterized by `S : PatchSink`.
///
/// Shares identical incremental parsing (`Parser::draft_changes` / `Draft::commit`),
/// single-pass `Verifier` checks, typestate `VerifiedTree` / `PatchBatch`,
/// `SessionBaseline` remount planning, and `DryRunModel` validation across
/// native headless harnesses and browser JS DOM sessions.

///|
#non_exhaustive
pub suberror SessionError {
  InvalidSource(String)
  BaseRevisionMismatch(expected~ : Int32, actual~ : Int32)
  RevisionExhausted
  VerificationFailed(diagnostics~ : ReadOnlyArray[JsxDiagnostic])
  DryRunFailed(message~ : String, diagnostics~ : ReadOnlyArray[JsxDiagnostic])
  SinkFailure(message~ : String, diagnostics~ : ReadOnlyArray[JsxDiagnostic])
}

///|
pub struct RenderResult {
  revision : Int32
  mounted_ids : ReadOnlyArray[Int32]
  diagnostics : ReadOnlyArray[JsxDiagnostic]
  must_remount : Bool
}

///|
/// Cohesive incremental-source state owned by a `Session`.
/// Kept separate from the currently displayed UI state so projected commits
/// (`commit_tree`) never overwrite the parser's Delta syntax baseline.
priv struct SourceState {
  parser : @loom.Parser
  mut last_proj : @core.ProjNode[@jsx.JsxNode]?
  mut syntax_diagnostics : ReadOnlyArray[JsxDiagnostic]
  mut next_node_id : Int32
}

///|
struct Session[S] {
  source : SourceState
  sink : S
  verifier : Verifier
  mode : VerificationMode
  mut baseline : SessionBaseline
  mut mounted_ids : ReadOnlyArray[Int32]
  mut diagnostics : ReadOnlyArray[JsxDiagnostic]
  mut dry_run_model : DryRunModel
}

///|
fn has_mount_boundary_transition(
  old : @core.ProjNode[@jsx.JsxNode],
  new : @core.ProjNode[@jsx.JsxNode],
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
pub fn[S : PatchSink] Session::Session(
  source : String,
  sink : S,
  verifier~ : Verifier = Verifier(),
  mode~ : VerificationMode = Strict,
) -> Session[S] raise SessionError {
  let parser = @loom.Parser(
    source,
    @jsx.jsx_language,
    source_id=new_source_id(),
  )
  let session : Session[S] = {
    source: {
      parser,
      last_proj: None,
      syntax_diagnostics: [],
      next_node_id: 0,
    },
    sink,
    verifier,
    mode,
    baseline: SessionBaseline::initial(),
    mounted_ids: [],
    diagnostics: [],
    dry_run_model: DryRunModel(),
  }
  ignore(session.render_initial())
  session
}

///|
pub fn[S] Session::diagnostics(
  self : Session[S],
) -> ReadOnlyArray[JsxDiagnostic] {
  self.diagnostics
}

///|
pub fn[S] Session::revision(self : Session[S]) -> Int32 {
  self.baseline.revision
}

///|
pub fn[S] Session::mounted_ids(self : Session[S]) -> ReadOnlyArray[Int32] {
  self.mounted_ids
}

///|
pub fn[S] Session::source(self : Session[S]) -> String {
  self.source.parser.snapshot().source
}

///|
pub fn[S] Session::sink(self : Session[S]) -> S {
  self.sink
}

///|
pub fn[S] Session::dry_run_model(self : Session[S]) -> DryRunModel {
  self.dry_run_model
}

///|
fn[S : PatchSink] Session::render_initial(
  self : Session[S],
) -> RenderResult raise SessionError {
  guard self.baseline.begin_render() is Some(permit) else {
    raise RevisionExhausted
  }
  let snapshot = self.source.parser.snapshot()
  let (proj, next_node_id) = @jsx_proj.project_jsx_syntax(
    snapshot.syntax,
    prev?=self.source.last_proj,
    next_id=self.source.next_node_id,
  )
  let syntax_check : SyntaxCheck = match self.mode {
    Strict => Strict
    Delta => DeltaBaseline
    Streaming => Streaming
  }
  let verified = self.verifier.verify_with_syntax(
    proj,
    source=snapshot.source,
    syntax_diagnostics=Some(snapshot.diagnostics),
    syntax_check~,
  ) catch {
    VerificationFailed(diagnostics) => raise VerificationFailed(diagnostics~)
  }
  self.commit_verified(permit, verified, origin=Source, () => {
    self.source.next_node_id = next_node_id
    self.source.last_proj = Some(proj)
    self.source.syntax_diagnostics = verified.syntax_diagnostics
  })
}

///|
pub fn[S : PatchSink] Session::render(
  self : Session[S],
  next_source : String,
) -> RenderResult raise SessionError {
  guard self.baseline.begin_render() is Some(permit) else {
    raise RevisionExhausted
  }
  let old_source = self.source.parser.snapshot().source
  let changes = @text_change.ChangeSet::diff(old_source, next_source) catch {
    err => raise InvalidSource("invalid source text: \{err}")
  }
  let draft = try! self.source.parser.draft_changes(changes)
  let (proj, next_node_id) = @jsx_proj.project_jsx_syntax(
    draft.syntax,
    prev?=self.source.last_proj,
    next_id=self.source.next_node_id,
  )
  let syntax_check : SyntaxCheck = match self.mode {
    Strict => Strict
    Delta => DeltaEdit(self.source.syntax_diagnostics, changes)
    Streaming => Streaming
  }
  let verified = self.verifier.verify_with_syntax(
    proj,
    source=next_source,
    syntax_diagnostics=Some(draft.diagnostics),
    syntax_check~,
  ) catch {
    VerificationFailed(diagnostics) => raise VerificationFailed(diagnostics~)
  }
  let transition = self.source.last_proj is Some(old) &&
    has_mount_boundary_transition(old, proj)
  self.commit_verified(
    permit,
    verified,
    origin=Source,
    () => {
      ignore(try! draft.commit())
      self.source.next_node_id = next_node_id
      self.source.last_proj = Some(proj)
      self.source.syntax_diagnostics = verified.syntax_diagnostics
    },
    structural_transition=transition,
  )
}

///|
pub fn[S : PatchSink] Session::commit_tree(
  self : Session[S],
  projection : @core.ProjNode[@jsx.JsxNode],
  base_revision~ : Int32,
) -> RenderResult raise SessionError {
  guard self.baseline.revision == base_revision else {
    raise BaseRevisionMismatch(
      expected=self.baseline.revision,
      actual=base_revision,
    )
  }
  guard self.baseline.begin_render() is Some(permit) else {
    raise RevisionExhausted
  }
  let verified = self.verifier.verify_with_syntax(
    projection,
    source="",
    syntax_diagnostics=None,
    syntax_check=Strict,
  ) catch {
    VerificationFailed(diagnostics) => raise VerificationFailed(diagnostics~)
  }
  self.commit_verified(permit, verified, origin=Projected, () => {
    self.source.last_proj = None
  })
}

///|
fn[S : PatchSink] Session::commit_verified(
  self : Session[S],
  permit : RenderPermit,
  verified : VerifiedTree,
  origin~ : RenderKind,
  on_commit : () -> Unit,
  structural_transition~ : Bool = false,
) -> RenderResult raise SessionError {
  let plan = permit.plan(origin, structural_transition~)
  let diagnostics = verified.diagnostics()
  let existing : ArrayView[Int32] = if plan.must_remount {
    [][:]
  } else {
    self.mounted_ids[:]
  }
  let (batch, next_mounted_ids) = verified.diff(existing)
  let dry_run_base = if plan.must_remount {
    DryRunModel()
  } else {
    self.dry_run_model
  }
  errdefer {
    self.baseline = plan.fail()
  }
  let next_dry_run = dry_run_base.apply_batch(batch) catch {
    DryRunApplyFailed(message) => raise DryRunFailed(message~, diagnostics~)
  }
  PatchSink::apply(self.sink, batch, remount=plan.must_remount) catch {
    SinkApplyFailed(message) => raise SinkFailure(message~, diagnostics~)
  }
  on_commit()
  self.baseline = plan.commit()
  self.mounted_ids = next_mounted_ids
  self.dry_run_model = next_dry_run
  let outcome : RenderResult = {
    revision: self.baseline.revision,
    mounted_ids: self.mounted_ids,
    diagnostics,
    must_remount: plan.must_remount,
  }
  self.diagnostics = diagnostics
  outcome
}
