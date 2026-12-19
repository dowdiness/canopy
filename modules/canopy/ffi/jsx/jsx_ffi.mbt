///| FFI surface for single-shot JSX parsing.

///|
fn jsx_attr_value_to_json(value : @jsx_ast.JsxAttrValue) -> Json {
  match value {
    @jsx_ast.JsxAttrValue::StringLit(s) => Json::string(s)
    @jsx_ast.JsxAttrValue::ExprSpan(raw~) =>
      Json::object({
        "type": Json::string("expr-span"),
        "raw": Json::string(raw),
      })
    @jsx_ast.JsxAttrValue::Bare =>
      Json::object({ "type": Json::string("bare") })
  }
}

///|
fn jsx_attr_to_json(attr : @jsx_ast.JsxAttr) -> Json {
  Json::object({
    "name": Json::string(attr.name),
    "value": jsx_attr_value_to_json(attr.value),
  })
}

///|
fn kind_to_json(kind : @jsx_ast.JsxNode) -> Json {
  match kind {
    @jsx_ast.JsxNode::Root(children~) =>
      Json::object({
        "tag": Json::string("Root"),
        "childrenCount": Json::number(children.length().to_double()),
      })
    @jsx_ast.JsxNode::Element(tag~, attrs~, children~) =>
      Json::object({
        "tag": Json::string(tag),
        "attrs": Json::array(attrs.map(jsx_attr_to_json)),
        "childrenCount": Json::number(children.length().to_double()),
      })
    @jsx_ast.JsxNode::Fragment(children~) =>
      Json::object({
        "tag": Json::string("Fragment"),
        "childrenCount": Json::number(children.length().to_double()),
      })
    @jsx_ast.JsxNode::Text(s) =>
      Json::object({ "tag": Json::string("Text"), "value": Json::string(s) })
    @jsx_ast.JsxNode::ExprSpan(raw~) =>
      Json::object({
        "tag": Json::string("ExprSpan"),
        "value": Json::string(raw),
      })
    @jsx_ast.JsxNode::Error(s) =>
      Json::object({ "tag": Json::string("Error"), "value": Json::string(s) })
  }
}

///|
fn proj_node_to_json(node : @canopy_core.ProjNode[@jsx_ast.JsxNode]) -> Json {
  let children : Array[Json] = node.children.map(proj_node_to_json)
  let kind_tag = node.kind.kind_tag()
  Json::object({
    "nodeId": Json::number(node.node_id.to_double()),
    "kindTag": Json::string(kind_tag),
    "kind": kind_to_json(node.kind),
    "children": Json::array(children),
  })
}

///|
/// Parse JSX text and return the ProjNode tree as a plain JS object.
#export_name("parseJsx")
pub fn parse_jsx(text : String) -> @js.Any {
  let (proj, diagnostics) = @jsx_proj.parse_to_proj_node(
    allocate_jsx_source_id(),
    text,
  ) catch {
    @loomcore.LexError(message) => {
      let res = @js.object()
      res.set("success", @js.any(false))
      res.set("error", error_object_js("LexError", message))
      return res
    }
    error => {
      let res = @js.object()
      res.set("success", @js.any(false))
      res.set("error", error_object_js("ParseError", error.to_string()))
      return res
    }
  }
  let res = @js.object()
  res.set("success", @js.any(true))
  res.set("root", json_to_js(proj_node_to_json(proj)))
  res.set("diagnostics", string_array_to_js(diagnostics))
  res
}
