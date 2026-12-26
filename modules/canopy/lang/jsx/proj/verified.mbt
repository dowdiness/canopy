///| Compile-time typestate boundary: abstract VerifiedProjection & VerifiedPatchBatch,
/// Readonly VerificationError, and `#valtype` SyntaxCheck ADT.

///|
pub suberror VerificationError {
  VerificationFailed(ReadOnlyArray[JsxDiagnostic])
}

///|
/// Internal syntax-verification strategy. Invalid combinations (such as
/// Strict mode with a Delta changeset) are unrepresentable.
priv enum SyntaxCheck {
  Strict
  DeltaBaseline
  DeltaEdit(ReadOnlyArray[JsxDiagnostic], @text_change.ChangeSet)
}

///|
/// Abstract typestate token: can only be constructed by `PassPipeline::verify*`.
struct VerifiedTree {
  root : @core.ProjNode[@jsx.JsxNode]
  diagnostics : ReadOnlyArray[JsxDiagnostic]
  syntax_diagnostics : ReadOnlyArray[JsxDiagnostic]
  origin : RenderKind
}

///|
pub fn VerifiedTree::root(self : VerifiedTree) -> @core.ProjNode[@jsx.JsxNode] {
  self.root
}

///|
pub fn VerifiedTree::diagnostics(
  self : VerifiedTree,
) -> ReadOnlyArray[JsxDiagnostic] {
  self.diagnostics
}

///|
/// Abstract typestate token: can only be constructed by `reconcile_verified`.
/// Exposes an immutable `ArrayView[DomPatch]` so external sinks cannot mutate it.
struct PatchBatch {
  patches : Array[DomPatch]
}

///|
pub fn PatchBatch::patches(self : PatchBatch) -> ArrayView[DomPatch] {
  self.patches[:]
}

///|
/// Verify a projected JSX tree through `PassPipeline` (always strict security).
pub fn Verifier::verify(
  self : Verifier,
  root : @core.ProjNode[@jsx.JsxNode],
  source~ : String = "",
) -> VerifiedTree raise VerificationError {
  self.verify_with_syntax(
    root,
    source~,
    syntax_diagnostics=None,
    origin=Projected,
    syntax_check=Strict,
  )
}

///|
/// Package-internal verification combining syntax diagnostics and policy passes:
/// - Policy / security diagnostics are ALWAYS blocking regardless of `SyntaxCheck`.
/// - Syntax diagnostics follow `SyntaxCheck::{Strict, DeltaBaseline, DeltaEdit}`.
fn Verifier::verify_with_syntax(
  self : Verifier,
  root : @core.ProjNode[@jsx.JsxNode],
  source~ : String,
  syntax_diagnostics~ : @loom.DiagnosticSet?,
  origin~ : RenderKind,
  syntax_check~ : SyntaxCheck,
) -> VerifiedTree raise VerificationError {
  let syntax_diags : Array[JsxDiagnostic] = match syntax_diagnostics {
    Some(syntax_set) =>
      syntax_diagnostics_to_jsx(
        syntax_set,
        @diagnostic.LineIndex::LineIndex(source),
      )
    None => []
  }
  let policy_diags = self.check(root, source)
  let all_diags : Array[JsxDiagnostic] = []
  for d in syntax_diags {
    all_diags.push(d)
  }
  for d in policy_diags {
    all_diags.push(d)
  }
  // Security / policy errors ALWAYS block regardless of syntax mode.
  for d in policy_diags {
    if d.severity == Error {
      raise VerificationFailed(ReadOnlyArray::from_array(all_diags))
    }
  }
  let blocking_syntax : Array[JsxDiagnostic] = match syntax_check {
    Strict => syntax_diags.filter(d => d.severity == Error)
    DeltaBaseline => []
    DeltaEdit(before_syntax, change_set) =>
      find_new_diagnostics(before_syntax, syntax_diags, change_set).filter(d => {
        d.severity == Error
      })
  }
  if !blocking_syntax.is_empty() {
    raise VerificationFailed(ReadOnlyArray::from_array(all_diags))
  }
  {
    root,
    diagnostics: ReadOnlyArray::from_array(all_diags),
    syntax_diagnostics: ReadOnlyArray::from_array(syntax_diags),
    origin,
  }
}

///|
/// Reconcile a verified projection into an abstract `VerifiedPatchBatch`.

///|
/// Reconcile a verified tree against currently mounted node IDs into a `PatchBatch`.
pub fn VerifiedTree::diff(
  self : VerifiedTree,
  existing_ids : ArrayView[Int32],
) -> (PatchBatch, ReadOnlyArray[Int32]) {
  let (patches, next_ids) = reconcile(self.root, existing_ids)
  ({ patches, }, ReadOnlyArray::from_array(next_ids))
}

///|
/// Apply a verified patch batch to `DryRunModel`.
pub fn DryRunModel::apply_batch(
  self : DryRunModel,
  batch : PatchBatch,
) -> Result[DryRunModel, String] {
  self.apply(batch.patches)
}
