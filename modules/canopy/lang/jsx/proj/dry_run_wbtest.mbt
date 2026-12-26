///|
/// Whitebox tests for the pure model behind the JSX commit boundary.
fn DryRunModel::shape(self : DryRunModel) -> String {
  shape_children(self.children)
}

///|
fn shape_children(children : Array[DryRunNode]) -> String {
  "[" + children.map(shape_node).join(",") + "]"
}

///|
fn shape_node(node : DryRunNode) -> String {
  match node {
    DryRunNode::Element(id=node_id, tag~, attrs~, children~) =>
      "E(" +
      node_id.to_string() +
      "," +
      tag +
      "," +
      attrs.length().to_string() +
      "," +
      shape_children(children) +
      ")"
    DryRunNode::Text(id=node_id, text=value) =>
      "T(" + node_id.to_string() + "," + value + ")"
    DryRunNode::ExprSpan(id=node_id, raw~) =>
      "X(" + node_id.to_string() + "," + raw + ")"
  }
}

///|
test "dry run preserves mixed sibling order and applies nested updates" {
  let first = DryRunModel()
    .apply([
      DomPatch::MakeElement(
        parent_id=-1,
        node_id=1,
        tag="div",
        attrs=[],
        index=0,
      ),
      DomPatch::MakeText(parent_id=1, node_id=2, text="a", index=0),
      DomPatch::MakeElement(
        parent_id=1,
        node_id=3,
        tag="span",
        attrs=[],
        index=1,
      ),
      DomPatch::MakeText(parent_id=3, node_id=4, text="inside", index=0),
      DomPatch::MakeExprSpan(parent_id=1, node_id=5, raw="value", index=2),
    ])
    .unwrap()
  inspect(
    first.shape(),
    content="[E(1,div,0,[T(2,a),E(3,span,0,[T(4,inside)]),X(5,value)])]",
  )

  let updated = first
    .apply([
      DomPatch::SetText(node_id=4, text="changed"),
      DomPatch::SetExpr(node_id=5, raw="next"),
    ])
    .unwrap()
  inspect(
    updated.shape(),
    content="[E(1,div,0,[T(2,a),E(3,span,0,[T(4,changed)]),X(5,next)])]",
  )
  // apply() is a pure state transition from the caller's perspective.
  inspect(
    first.shape(),
    content="[E(1,div,0,[T(2,a),E(3,span,0,[T(4,inside)]),X(5,value)])]",
  )
}

///|
test "dry run releases before evaluating insertion indexes" {
  let first = DryRunModel()
    .apply([
      DomPatch::MakeElement(
        parent_id=-1,
        node_id=1,
        tag="div",
        attrs=[],
        index=0,
      ),
      DomPatch::MakeText(parent_id=1, node_id=2, text="a", index=0),
      DomPatch::MakeText(parent_id=1, node_id=3, text="b", index=1),
      DomPatch::MakeText(parent_id=1, node_id=4, text="c", index=2),
    ])
    .unwrap()
  let updated = first
    .apply([
      DomPatch::Release(node_id=3),
      DomPatch::MakeText(parent_id=1, node_id=5, text="new", index=1),
    ])
    .unwrap()
  inspect(updated.shape(), content="[E(1,div,0,[T(2,a),T(5,new),T(4,c)])]")
}

///|
test "dry run rejects an invalid parent without mutating the prior model" {
  let first = DryRunModel()
    .apply([
      DomPatch::MakeElement(
        parent_id=-1,
        node_id=1,
        tag="div",
        attrs=[],
        index=0,
      ),
    ])
    .unwrap()
  let failed = first.apply([
    DomPatch::MakeText(parent_id=99, node_id=2, text="orphan", index=0),
  ])
  match failed {
    Ok(_) => fail("invalid patch unexpectedly succeeded")
    Err(message) => inspect(message, content="missing parent node: 99")
  }
  inspect(first.shape(), content="[E(1,div,0,[])]")
}

///|
test "dry run preserves string attributes verbatim and filters reserved/expr attrs" {
  let model = DryRunModel()
    .apply([
      DomPatch::MakeElement(
        parent_id=-1,
        node_id=1,
        tag="div",
        attrs=[
          @jsx.JsxAttr::JsxAttr(
            name="data-label",
            value=@jsx.JsxAttrValue::StringLit("a&b"),
          ),
          @jsx.JsxAttr::JsxAttr(
            name="data-other",
            value=@jsx.JsxAttrValue::StringLit("a&amp;b"),
          ),
          @jsx.JsxAttr::JsxAttr(
            name="data-node-id",
            value=@jsx.JsxAttrValue::StringLit("spoof"),
          ),
          @jsx.JsxAttr::JsxAttr(name="hidden", value=@jsx.JsxAttrValue::Bare),
          @jsx.JsxAttr::JsxAttr(
            name="data-expression",
            value=@jsx.JsxAttrValue::ExprSpan(raw="value"),
          ),
          @jsx.JsxAttr::JsxAttr(
            name="data-label",
            value=@jsx.JsxAttrValue::StringLit("last&value"),
          ),
        ],
        index=0,
      ),
    ])
    .unwrap()
  let attrs = match model.children[0] {
    DryRunNode::Element(attrs~, ..) => attrs
    _ => fail("expected a root element")
  }
  assert_eq(attrs.length(), 3)
  assert_eq(attrs[0], ("data-label", "last&value"))
  assert_eq(attrs[1], ("data-other", "a&amp;b"))
  assert_eq(attrs[2], ("hidden", ""))
}
