// LanguageCapabilities: closure-based extension points for language-specific
// behavior in the generic view pipeline. Stored in SyncEditor[T].

///|
/// Language-specific callbacks injected into the generic SyncEditor view pipeline.
/// Closures capture language-specific state (e.g. eval memos) internally.
struct LanguageCapabilities[T] {
  get_annotations : (() -> Map[@core.NodeId, Array[@protocol.ViewAnnotation]])?
  get_decorations : (() -> Array[@protocol.Decoration])?
  get_diagnostics : (() -> (String, @loom_core.DiagnosticSet)?)?
  to_view_node : ((
    @core.ProjNode[T],
    @core.SourceMap,
    Map[@core.NodeId, Array[@protocol.ViewAnnotation]],
    String?,
  ) -> @protocol.ViewNode)?
  pretty_post_process : ((@pretty.Layout[@pretty.SyntaxCategory]) -> @pretty.Layout[
    @pretty.SyntaxCategory,
  ])?
}

///|
/// Construct language capabilities. Omitted hooks default to no-op / generic
/// behavior.
pub fn[T] LanguageCapabilities::LanguageCapabilities(
  get_annotations? : () -> Map[@core.NodeId, Array[@protocol.ViewAnnotation]],
  get_decorations? : () -> Array[@protocol.Decoration],
  get_diagnostics? : () -> (String, @loom_core.DiagnosticSet)?,
  to_view_node? : (
    @core.ProjNode[T],
    @core.SourceMap,
    Map[@core.NodeId, Array[@protocol.ViewAnnotation]],
    String?,
  ) -> @protocol.ViewNode,
  pretty_post_process? : (@pretty.Layout[@pretty.SyntaxCategory]) -> @pretty.Layout[
    @pretty.SyntaxCategory,
  ],
) -> LanguageCapabilities[T] {
  {
    get_annotations,
    get_decorations,
    get_diagnostics,
    to_view_node,
    pretty_post_process,
  }
}

///|
pub impl[T] Default for LanguageCapabilities[T] with fn default() {
  LanguageCapabilities()
}
