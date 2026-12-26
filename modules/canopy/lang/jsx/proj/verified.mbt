///| Compile-time typestate boundary: recursively immutable `VerifiedNode`,
/// abstract `VerifiedTree` & `PatchBatch`, Readonly `VerificationError`, and
/// `SyntaxCheck` ADT.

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
  Streaming
}

///|
/// Recursively immutable snapshot of a verified JSX projection node.
/// Unlike `@core.ProjNode`, `children` is backed by a fresh `ReadOnlyArray`,
/// so mutating the input `ProjNode` after verification cannot affect a
/// `VerifiedTree` or its `diff()` output.
#derive(Eq, Debug)
pub struct VerifiedNode {
  node_id : Int32
  kind : @jsx.JsxNode
  start : Int32
  end : Int32
  children : ReadOnlyArray[VerifiedNode]
}

///|
fn freeze_proj_node(node : @core.ProjNode[@jsx.JsxNode]) -> VerifiedNode {
  let children = ReadOnlyArray::from_array(node.children.map(freeze_proj_node))
  {
    node_id: node.node_id,
    kind: node.kind,
    start: node.start,
    end: node.end,
    children,
  }
}

///|
/// Abstract typestate token: can only be constructed by `Verifier::verify*`.
struct VerifiedTree {
  root : VerifiedNode
  diagnostics : ReadOnlyArray[JsxDiagnostic]
  syntax_diagnostics : ReadOnlyArray[JsxDiagnostic]
  origin : RenderKind
}

///|
pub fn VerifiedTree::root(self : VerifiedTree) -> VerifiedNode {
  self.root
}

///|
pub fn VerifiedTree::diagnostics(
  self : VerifiedTree,
) -> ReadOnlyArray[JsxDiagnostic] {
  self.diagnostics
}

///|
/// Abstract typestate token: can only be constructed by `VerifiedTree::diff`.
/// Exposes an immutable `ArrayView[DomPatch]` so external sinks cannot mutate it.
struct PatchBatch {
  patches : Array[DomPatch]
}

///|
pub fn PatchBatch::patches(self : PatchBatch) -> ArrayView[DomPatch] {
  self.patches[:]
}

///|
/// Verify a projected JSX tree through `Verifier` (always strict security).
/// Freezes the input tree before verification so post-verify mutations to
/// the caller's `ProjNode` cannot invalidate the returned `VerifiedTree`.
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
/// - Freezes the input projection into a recursively immutable `VerifiedNode`
///   before running policy checks.
/// - Policy / security diagnostics are ALWAYS blocking regardless of `SyntaxCheck`.
/// - Syntax diagnostics follow `SyntaxCheck::{Strict, DeltaBaseline, DeltaEdit, Streaming}`.
fn Verifier::verify_with_syntax(
  self : Verifier,
  root : @core.ProjNode[@jsx.JsxNode],
  source~ : String,
  syntax_diagnostics~ : @loom.DiagnosticSet?,
  origin~ : RenderKind,
  syntax_check~ : SyntaxCheck,
) -> VerifiedTree raise VerificationError {
  let frozen = freeze_proj_node(root)
  let syntax_diags : Array[JsxDiagnostic] = match syntax_diagnostics {
    Some(syntax_set) =>
      syntax_diagnostics_to_jsx(
        syntax_set,
        @diagnostic.LineIndex::LineIndex(source),
      )
    None => []
  }
  let policy_diags = self.check_frozen(frozen, source)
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
    DeltaBaseline | Streaming => []
    DeltaEdit(before_syntax, change_set) =>
      find_new_diagnostics(before_syntax, syntax_diags, change_set).filter(d => {
        d.severity == Error
      })
  }
  if !blocking_syntax.is_empty() {
    raise VerificationFailed(ReadOnlyArray::from_array(all_diags))
  }
  {
    root: frozen,
    diagnostics: ReadOnlyArray::from_array(all_diags),
    syntax_diagnostics: ReadOnlyArray::from_array(syntax_diags),
    origin,
  }
}

///|
/// Reconcile a verified tree against currently mounted node IDs into a `PatchBatch`.
pub fn VerifiedTree::diff(
  self : VerifiedTree,
  existing_ids : ArrayView[Int32],
) -> (PatchBatch, ReadOnlyArray[Int32]) {
  let (patches, next_ids) = reconcile_verified(self.root, existing_ids)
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
