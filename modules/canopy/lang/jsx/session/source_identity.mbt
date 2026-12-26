///| Monotonic SourceId allocator and single-shot JSX parse helper.

///|
let next_jsx_source_identity : Ref[Int32] = { val: 0, }

///|
pub fn new_source_id() -> @diagnostic.SourceId {
  let identity = next_jsx_source_identity.val
  next_jsx_source_identity.val = identity + 1
  @diagnostic.SourceId("canopy-jsx:" + identity.to_string())
}

///|
/// Parse source and return both the projected tree and 1-based structured
/// diagnostics (combining syntax diagnostics and optional policy passes).
pub fn parse(
  text : String,
  source_id~ : @diagnostic.SourceId = new_source_id(),
  verifier? : Verifier,
) -> (@core.ProjNode[@jsx.JsxNode], ReadOnlyArray[JsxDiagnostic]) {
  let (cst, diagnostics) = @jsx.parse_cst(source_id, text)
  let syntax_node = @seam.SyntaxNode(cst)
  let line_index = @diagnostic.LineIndex::LineIndex(text)
  let out = syntax_diagnostics_to_jsx(diagnostics, line_index)
  let root = @jsx_proj.syntax_to_proj_node(syntax_node, Ref(0))
  if verifier is Some(v) {
    for d in v.check(root, text) {
      out.push(d)
    }
  }
  (root, ReadOnlyArray::from_array(out))
}
