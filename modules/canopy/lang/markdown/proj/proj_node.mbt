///| CST → ProjNode[@markdown.Node] projection for Markdown.
///
/// Uses `dowdiness/markdown/ir` to obtain `@markdown.Node` values from the
/// same parse snapshot as the positioned syntax tree. The ProjNode tree
/// structure mirrors the block container hierarchy; leaf ProjNodes carry full
/// `@markdown.Node` subtrees.

///|
/// Convenience: parse source and project in one call (for tests and REPL).
pub fn parse_to_proj_node(
  source_id : @diagnostic.SourceId,
  text : String,
) -> (@core.ProjNode[@markdown.Node], Array[String]) {
  let (cst, diagnostics) = @md_cst.parse(source_id, text)
  let syntax_node = @seam.SyntaxNode(cst)
  let ir_root = @md_ir.from_syntax(source_id, syntax_node, diagnostics~)
  let errors = diagnostics.items().iter().map(d => d.message).collect()
  let root = build_proj_tree(syntax_node, ir_root, Ref(0))
  (root, errors)
}

///|
/// Derive the canonical Markdown IR tree from a `@loom_reactive.Parser`.
pub fn derive_markdown_ir(
  parser : @loom_reactive.Parser,
) -> @incr.Derived[@markdown.Node] {
  @incr.Derived::Derived(
    parser.runtime(),
    () => @md_ir.from_syntax_snapshot(parser.state().get_or_abort()),
    label="markdown_ir",
  )
}

///|
pub fn syntax_to_proj_node(
  source_id : @diagnostic.SourceId,
  node : @seam.SyntaxNode,
  counter : Ref[Int32],
  diagnostics? : @loom.DiagnosticSet,
) -> @core.ProjNode[@markdown.Node] {
  let ir = @md_ir.from_syntax(source_id, node, diagnostics?)
  build_proj_tree(node, ir, counter)
}

///|
fn build_proj_tree(
  syntax_node : @seam.SyntaxNode,
  block : @markdown.Node,
  counter : Ref[Int32],
) -> @core.ProjNode[@markdown.Node] {
  match block.view() {
    @markdown.View::Document =>
      build_container(
        syntax_node,
        block,
        collect_block_children(syntax_node),
        counter,
      )
    @markdown.View::UnorderedList(..) | @markdown.View::OrderedList(..) =>
      build_container(
        syntax_node,
        block,
        collect_syntax_children(
          syntax_node,
          @md_syntax.SyntaxKind::ListItemNode,
        ),
        counter,
      )
    _ => @core.ProjNode::leaf(block, syntax_node, counter)
  }
}

///|
fn build_container(
  syntax_node : @seam.SyntaxNode,
  block : @markdown.Node,
  syntax_children : Array[@seam.SyntaxNode],
  counter : Ref[Int32],
) -> @core.ProjNode[@markdown.Node] {
  let block_children = block.children()
  guard syntax_children.length() == block_children.length() else {
    abort(
      "Markdown projection child mismatch for " +
      @md_syntax.SyntaxKind::from_raw(syntax_node.kind()).to_string() +
      ": syntax=" +
      syntax_children.length().to_string() +
      " ir=" +
      block_children.length().to_string(),
    )
  }
  let children : Array[@core.ProjNode[@markdown.Node]] = []
  for i in 0..<syntax_children.length() {
    children.push(
      build_proj_tree(syntax_children[i], block_children[i], counter),
    )
  }
  @core.ProjNode::branch(
    block,
    syntax_node.start(),
    syntax_node.end(),
    children,
    counter,
  )
}

///|
fn collect_block_children(node : @seam.SyntaxNode) -> Array[@seam.SyntaxNode] {
  let result : Array[@seam.SyntaxNode] = []
  for child in node.children() {
    if is_block_node(@md_syntax.SyntaxKind::from_raw(child.kind())) {
      result.push(child)
    }
  }
  result
}

///|
fn collect_syntax_children(
  node : @seam.SyntaxNode,
  kind : @md_syntax.SyntaxKind,
) -> Array[@seam.SyntaxNode] {
  let result : Array[@seam.SyntaxNode] = []
  for child in node.children() {
    if @md_syntax.SyntaxKind::from_raw(child.kind()) == kind {
      result.push(child)
    }
  }
  result
}

///|
fn is_block_node(kind : @md_syntax.SyntaxKind) -> Bool {
  // Keep aligned with `lower_container_child_with_diags` in
  // `dowdiness/markdown/ir/lowering.mbt`.
  match kind {
    HeadingNode
    | ParagraphNode
    | BlockQuoteNode
    | UnorderedListNode
    | OrderedListNode
    | FencedCodeBlockNode
    | IndentedCodeBlockNode
    | HtmlBlockNode
    | ThematicBreakNode
    | ErrorNode => true
    _ => false
  }
}

///|
/// Convert a Markdown projection to the wire ViewNode shape.
pub fn proj_to_view_node(
  node : @core.ProjNode[@markdown.Node],
  source_map : @core.SourceMap,
  annotations~ : Map[@core.NodeId, Array[@protocol.ViewAnnotation]] = Map([]),
  source_text~ : String? = None,
) -> @protocol.ViewNode {
  @protocol.proj_to_view_node(
    markdown_ops,
    node,
    source_map,
    annotations~,
    source_text~,
  )
}

///|
/// Build the 3-memo pipeline (proj, registry, source_map) for the Markdown
/// projection.
pub fn build_markdown_projection_memos(
  parser : @loom_reactive.Parser,
  ast : @incr.Derived[@markdown.Node],
  identity_hints? : @core.IdentityHintConsumer,
) -> (
  @incr.Derived[@core.ProjNode[@markdown.Node]?],
  @incr.Derived[Map[@core.NodeId, @core.ProjNode[@markdown.Node]]],
  @incr.Derived[@core.SourceMap],
) {
  let bundle = build_markdown_projection_memos_with_heading_side_table(
    parser,
    ast,
    identity_hints?,
  )
  (bundle.proj_memo, bundle.registry_memo, bundle.source_map_memo)
}

///|
#warnings("-struct_never_constructed-unused_field")
priv struct MarkdownProjectionMemoBundle {
  proj_memo : @incr.Derived[@core.ProjNode[@markdown.Node]?]
  registry_memo : @incr.Derived[
    Map[@core.NodeId, @core.ProjNode[@markdown.Node]],
  ]
  source_map_memo : @incr.Derived[@core.SourceMap]
  heading_side_table_memo : @incr.Derived[HeadingSideTable]
}

///|
fn build_markdown_projection_memos_with_heading_side_table(
  parser : @loom_reactive.Parser,
  ast : @incr.Derived[@markdown.Node],
  identity_hints? : @core.IdentityHintConsumer,
) -> MarkdownProjectionMemoBundle {
  let (proj_memo, registry_memo, source_map_memo) = @core.build_projection_memos_with_identity_hints(
    parser.runtime(),
    parser.syntax_tree(),
    (syntax, counter) => build_proj_tree(syntax, ast.get_or_abort(), counter),
    populate_token_spans,
    (old, new_, counter, pending_hints, trace_ref) => {
      reconcile_markdown_projection_hinted(
        old,
        new_,
        counter,
        build_markdown_hints_map(pending_hints),
        trace_ref~,
      )
    },
    identity_hints?,
    label="markdown",
  )
  let heading_side_table_memo = build_markdown_heading_side_table_memo(
    parser, proj_memo, source_map_memo,
  )
  let source_map_with_heading_side_table = source_map_with_heading_side_table_dependency(
    parser.runtime(),
    source_map_memo,
    heading_side_table_memo,
  )
  {
    proj_memo,
    registry_memo,
    source_map_memo: source_map_with_heading_side_table,
    heading_side_table_memo,
  }
}

///|
fn source_map_with_heading_side_table_dependency(
  runtime : @incr.Runtime,
  source_map_memo : @incr.Derived[@core.SourceMap],
  heading_side_table_memo : @incr.Derived[HeadingSideTable],
) -> @incr.Derived[@core.SourceMap] {
  @incr.Derived::Derived(
    runtime,
    () => {
      let source_map = source_map_memo.get_or_abort()
      // Public Markdown callers already force the source map after projection
      // updates. Depend on the private side table here so those production reads
      // also advance the SDEG heading snapshot without exposing a new API.
      let _ = heading_side_table_memo.get_or_abort()
      source_map
    },
    label="markdown_source_map_with_heading_side_table",
  )
}
