///|
/// Whitebox tests for JSX projection (Task 2.2 Step 4 checkpoint).
let jsx_projection_test_source : @diagnostic.SourceId = @diagnostic.SourceId(
  "canopy-test:jsx-projection",
)

///|
test "parse and project basic element" {
  // parse_to_proj_node always wraps in Root (Task 1.2 Step 5: a streaming
  // prefix can legally have several roots) — the plan's original snippet
  // predates that AST divergence and asserted "Element" directly at the
  // top; check the wrapped element instead.
  let (root, errors) = parse_to_proj_node(
    jsx_projection_test_source, "<div>hello</div>",
  )
  inspect(errors.length(), content="0")
  inspect((jsx_ops.kind_tag)(root.kind), content="Root")
  inspect((jsx_ops.kind_tag)(root.children[0].kind), content="Element")
}

///|
test "projection: root wraps top-level nodes" {
  let (root, _) = parse_to_proj_node(jsx_projection_test_source, "<div/>")
  inspect((jsx_ops.kind_tag)(root.kind), content="Root")
  inspect(root.children.length(), content="1")
}

///|
test "projection: element with text child" {
  let (root, errors) = parse_to_proj_node(
    jsx_projection_test_source, "<p>hello world</p>",
  )
  inspect(errors.length(), content="0")
  let el = root.children[0]
  inspect(el.children.length(), content="1")
  inspect((jsx_ops.kind_tag)(el.children[0].kind), content="Text")
}

///|
test "projection: nested elements" {
  let (root, errors) = parse_to_proj_node(
    jsx_projection_test_source, "<div><h1>title</h1><p>body</p></div>",
  )
  inspect(errors.length(), content="0")
  let div = root.children[0]
  inspect(div.children.length(), content="2")
  inspect((jsx_ops.kind_tag)(div.children[0].kind), content="Element")
  inspect((jsx_ops.kind_tag)(div.children[1].kind), content="Element")
}

///|
test "projection: attrs are excluded from proj children" {
  let (root, errors) = parse_to_proj_node(
    jsx_projection_test_source, "<div class=\"a\" id=\"b\">x</div>",
  )
  inspect(errors.length(), content="0")
  let div = root.children[0]
  // Only the Text child appears — the two attrs must not be counted.
  inspect(div.children.length(), content="1")
  inspect((jsx_ops.kind_tag)(div.children[0].kind), content="Text")
}

///|
test "projection: expression span child" {
  let (root, errors) = parse_to_proj_node(
    jsx_projection_test_source, "<p>{title}</p>",
  )
  inspect(errors.length(), content="0")
  let p = root.children[0]
  inspect((jsx_ops.kind_tag)(p.children[0].kind), content="ExprSpan")
}

///|
test "projection: fragment" {
  let (root, errors) = parse_to_proj_node(
    jsx_projection_test_source, "<><span/><span/></>",
  )
  inspect(errors.length(), content="0")
  let fragment = root.children[0]
  inspect((jsx_ops.kind_tag)(fragment.kind), content="Fragment")
  inspect(fragment.children.length(), content="2")
}

///|
test "projection: unclosed element still exposes parsed children" {
  let (root, errors) = parse_to_proj_node(
    jsx_projection_test_source, "<div><span>text",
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
