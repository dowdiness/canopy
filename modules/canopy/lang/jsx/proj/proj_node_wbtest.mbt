///|
/// Whitebox tests for JSX projection (Task 2.2 Step 4 checkpoint).
let jsx_projection_test_source : @diagnostic.SourceId = @diagnostic.SourceId(
  "canopy-test:jsx-projection",
)

///|
fn parse(
  text : String,
  source_id~ : @diagnostic.SourceId = jsx_projection_test_source,
) -> (@core.ProjNode[@jsx.JsxNode], Array[String]) {
  let (cst, diagnostics) = @jsx.parse_cst(source_id, text)
  let root = syntax_to_proj_node(@seam.SyntaxNode(cst), Ref(0))
  let errors = diagnostics.iter().map(d => d.message).collect()
  (root, errors)
}

///|
test "parse and project basic element" {
  // parse_to_proj_node always wraps in Root (Task 1.2 Step 5: a streaming
  // prefix can legally have several roots) — the plan's original snippet
  // predates that AST divergence and asserted "Element" directly at the
  // top; check the wrapped element instead.
  let (root, errors) = parse(
    "<div>hello</div>",
    source_id=jsx_projection_test_source,
  )
  inspect(errors.length(), content="0")
  inspect((jsx_ops.kind_tag)(root.kind), content="Root")
  inspect((jsx_ops.kind_tag)(root.children[0].kind), content="Element")
}

///|
test "projection: root wraps top-level nodes" {
  let (root, _) = parse("<div/>", source_id=jsx_projection_test_source)
  inspect((jsx_ops.kind_tag)(root.kind), content="Root")
  inspect(root.children.length(), content="1")
}

///|
test "projection: element with text child" {
  let (root, errors) = parse(
    "<p>hello world</p>",
    source_id=jsx_projection_test_source,
  )
  inspect(errors.length(), content="0")
  let el = root.children[0]
  inspect(el.children.length(), content="1")
  inspect((jsx_ops.kind_tag)(el.children[0].kind), content="Text")
}

///|
test "projection: nested elements" {
  let (root, errors) = parse(
    "<div><h1>title</h1><p>body</p></div>",
    source_id=jsx_projection_test_source,
  )
  inspect(errors.length(), content="0")
  let div = root.children[0]
  inspect(div.children.length(), content="2")
  inspect((jsx_ops.kind_tag)(div.children[0].kind), content="Element")
  inspect((jsx_ops.kind_tag)(div.children[1].kind), content="Element")
}

///|
test "projection: attrs are excluded from proj children" {
  let (root, errors) = parse(
    "<div class=\"a\" id=\"b\">x</div>",
    source_id=jsx_projection_test_source,
  )
  inspect(errors.length(), content="0")
  let div = root.children[0]
  // Only the Text child appears — the two attrs must not be counted.
  inspect(div.children.length(), content="1")
  inspect((jsx_ops.kind_tag)(div.children[0].kind), content="Text")
}

///|
test "projection: expression span child" {
  let (root, errors) = parse(
    "<p>{title}</p>",
    source_id=jsx_projection_test_source,
  )
  inspect(errors.length(), content="0")
  let p = root.children[0]
  inspect((jsx_ops.kind_tag)(p.children[0].kind), content="ExprSpan")
}

///|
test "projection: fragment" {
  let (root, errors) = parse(
    "<><span/><span/></>",
    source_id=jsx_projection_test_source,
  )
  inspect(errors.length(), content="0")
  let fragment = root.children[0]
  inspect((jsx_ops.kind_tag)(fragment.kind), content="Fragment")
  inspect(fragment.children.length(), content="2")
}

///|
test "projection: unclosed element still exposes parsed children" {
  let (root, errors) = parse(
    "<div><span>text",
    source_id=jsx_projection_test_source,
  )
  // Design B case 2: diagnostics are pushed, but children are not
  // discarded.
  inspect(errors.length() > 0, content="true")
  let div = root.children[0]
  inspect((jsx_ops.kind_tag)(div.kind), content="Element")
  inspect(div.children.length(), content="1")
  let span = div.children[0]
  inspect(span.children.length(), content="1")
  inspect((jsx_ops.kind_tag)(span.children[0].kind), content="Text")
}

///|
test "jsx_ops matches Loom 277544f projection traits" {
  assert_true(
    (jsx_ops.same_kind)(
      @jsx.JsxNode::Element(tag="div", attrs=[], children=[]),
      @jsx.JsxNode::Element(tag="div", attrs=[], children=[]),
    ),
  )
  assert_false(
    (jsx_ops.same_kind)(
      @jsx.JsxNode::Element(tag="div", attrs=[], children=[]),
      @jsx.JsxNode::Element(tag="span", attrs=[], children=[]),
    ),
  )
  assert_true(
    (jsx_ops.same_kind)(@jsx.JsxNode::Text("a"), @jsx.JsxNode::Text("b")),
  )
  inspect(
    (jsx_ops.label)(@jsx.JsxNode::Element(tag="div", attrs=[], children=[])),
    content="<div>",
  )
  inspect((jsx_ops.label)(@jsx.JsxNode::Fragment(children=[])), content="<>")
  inspect(
    (jsx_ops.label)(
      @jsx.JsxNode::Root(children=[
        @jsx.JsxNode::Text("a"),
        @jsx.JsxNode::Text("b"),
      ]),
    ),
    content="[2 children]",
  )
  inspect((jsx_ops.label)(@jsx.JsxNode::ExprSpan(raw="x")), content="{x}")
  // Code-unit slicing at 30 would split the astral character on the boundary.
  let astral = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaa" + "\u{1D11E}" + "zzzzz"
  inspect(
    (jsx_ops.label)(@jsx.JsxNode::Text(astral)),
    content="aaaaaaaaaaaaaaaaaaaaaaaaaaaaa\u{1D11E}...",
  )
  inspect((jsx_ops.placeholder)(@jsx.JsxNode::Text("x")), content="...")
  let source = "<div a='x\"y'/>"
  let (ast, _diagnostics) = @jsx.parse_ast(jsx_projection_test_source, source)
  inspect((jsx_ops.unparse)(ast), content="<div a='x\"y'/>")
  let both = @jsx.JsxNode::Element(
    tag="a",
    attrs=[
      @jsx.JsxAttr::JsxAttr(
        name="b",
        value=@jsx.JsxAttrValue::StringLit("x\"y'z"),
      ),
    ],
    children=[],
  )
  inspect((jsx_ops.unparse)(both), content="<a b=\"x\\\"y'z\"/>")
  let fragment = @jsx.JsxNode::Root(children=[
    @jsx.JsxNode::Element(tag="br", attrs=[], children=[]),
    @jsx.JsxNode::Fragment(children=[@jsx.JsxNode::Text("hi")]),
  ])
  inspect((jsx_ops.unparse)(fragment), content="<br/><>hi</>")
  inspect((jsx_ops.unparse)(@jsx.JsxNode::Error("</span>")), content="</span>")
}

///|
test "jsx_ops.is_error covers malformed and missing input only" {
  let is_error = jsx_ops.is_error
  assert_true(is_error(Error("bad")))
  assert_true(is_error(Root(children=[])))
  assert_false(is_error(Root(children=[Text("a")])))
  assert_false(is_error(Fragment(children=[])))
}

///|
fn collect_proj_node_ids(
  node : @core.ProjNode[@jsx.JsxNode],
  ids : Array[Int32],
) -> Unit {
  ids.push(node.node_id)
  for child in node.children {
    collect_proj_node_ids(child, ids)
  }
}

///|
test "project_jsx_syntax preserves div id and keeps all NodeIds unique on child replacement" {
  let (before_cst, _) = @jsx.parse_cst(
    jsx_projection_test_source, "<div><a/><b/><c/></div>",
  )
  let (before, next_id) = project_jsx_syntax(
    @seam.SyntaxNode(before_cst),
    next_id=0,
  )
  let before_div_id = before.children[0].node_id

  let (after_cst, _) = @jsx.parse_cst(
    jsx_projection_test_source, "<div>X</div>",
  )
  let (after, after_next_id) = project_jsx_syntax(
    @seam.SyntaxNode(after_cst),
    prev=before,
    next_id~,
  )
  let after_div = after.children[0]
  assert_eq(after_div.node_id, before_div_id)
  assert_eq(after_div.children.length(), 1)
  assert_true(after_div.children[0].node_id != after_div.node_id)

  let ids : Array[Int32] = []
  collect_proj_node_ids(after, ids)
  let seen : Map[Int32, Bool] = Map([])
  for id in ids {
    assert_false(seen.contains(id))
    seen[id] = true
    assert_true(id < after_next_id)
  }
}

///|
/// Exact duplicate sibling keys preserve existing IDs positionally.
test "reconcile: duplicate exact siblings preserve identity order" {
  let (old_root, _) = parse(
    "<div><span>a</span><span>a</span></div>",
    source_id=jsx_projection_test_source,
  )
  let old_div = old_root.children[0]
  let (new_raw, _) = parse(
    "<div><span>a</span><span>a</span><span>a</span></div>",
    source_id=jsx_projection_test_source,
  )
  let new_root = reconcile_jsx_projection(old_root, new_raw, Ref(1000), None)
  let new_div = new_root.children[0]
  inspect(new_div.children[0].id() == old_div.children[0].id(), content="true")
  inspect(new_div.children[1].id() == old_div.children[1].id(), content="true")
  inspect(new_div.children[2].id() != old_div.children[0].id(), content="true")
  inspect(new_div.children[2].id() != old_div.children[1].id(), content="true")
  inspect(
    new_div.children[2].id() >= @core.NodeId::from_int(1000),
    content="true",
  )
}

///|
/// Removing an exact duplicate preserves the earliest existing identities.
test "reconcile: duplicate exact siblings preserve prefix on deletion" {
  let (old_root, _) = parse(
    "<div><span>a</span><span>a</span><span>a</span></div>",
    source_id=jsx_projection_test_source,
  )
  let old_div = old_root.children[0]
  let (new_raw, _) = parse(
    "<div><span>a</span><span>a</span></div>",
    source_id=jsx_projection_test_source,
  )
  let new_root = reconcile_jsx_projection(old_root, new_raw, Ref(1000), None)
  let new_div = new_root.children[0]
  inspect(new_div.children[0].id() == old_div.children[0].id(), content="true")
  inspect(new_div.children[1].id() == old_div.children[1].id(), content="true")
}

///|
/// Attribute differences are part of the exact subtree key, so a same-tag
/// middle insertion does not retarget either existing sibling.
test "reconcile: attribute-distinct siblings preserve exact identities" {
  let (old_root, _) = parse(
    "<div><span class=\"a\"/><span class=\"b\"/></div>",
    source_id=jsx_projection_test_source,
  )
  let old_div = old_root.children[0]
  let (new_raw, _) = parse(
    "<div><span class=\"a\"/><span class=\"x\"/><span class=\"b\"/></div>",
    source_id=jsx_projection_test_source,
  )
  let new_root = reconcile_jsx_projection(old_root, new_raw, Ref(1000), None)
  let new_div = new_root.children[0]
  inspect(new_div.children[0].id() == old_div.children[0].id(), content="true")
  inspect(new_div.children[2].id() == old_div.children[1].id(), content="true")
  inspect(new_div.children[1].id() != old_div.children[0].id(), content="true")
  inspect(new_div.children[1].id() != old_div.children[1].id(), content="true")
}

///|
test "reconcile: attribute key separates delimiter-containing values" {
  let one = @jsx.JsxNode::Element(
    tag="div",
    attrs=[
      @jsx.JsxAttr::JsxAttr(
        name="a",
        value=@jsx.JsxAttrValue::StringLit("x,b=string:y"),
      ),
    ],
    children=[],
  )
  let two = @jsx.JsxNode::Element(
    tag="div",
    attrs=[
      @jsx.JsxAttr::JsxAttr(name="a", value=@jsx.JsxAttrValue::StringLit("x")),
      @jsx.JsxAttr::JsxAttr(name="b", value=@jsx.JsxAttrValue::StringLit("y")),
    ],
    children=[],
  )
  inspect(jsx_exact_key(one) == jsx_exact_key(two), content="false")
}
