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
        "children_count": Json::number(children.length().to_double()),
      })
    @jsx_ast.JsxNode::Element(tag~, attrs~, children~) =>
      Json::object({
        "tag": Json::string(tag),
        "attrs": Json::array(attrs.map(jsx_attr_to_json)),
        "children_count": Json::number(children.length().to_double()),
      })
    @jsx_ast.JsxNode::Fragment(children~) =>
      Json::object({
        "tag": Json::string("Fragment"),
        "children_count": Json::number(children.length().to_double()),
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
    "node_id": Json::number(node.node_id.to_double()),
    "kind_tag": Json::string(kind_tag),
    "kind": kind_to_json(node.kind),
    "children": Json::array(children),
  })
}

///|
/// Parse JSX text and return the ProjNode tree as a plain JS object.
#export_name("parseJsx")
pub fn parse_jsx(text : String) -> @js.Any {
  let (proj, errors) = @jsx_proj.parse_to_proj_node(
    allocate_jsx_source_id(),
    text,
  ) catch {
    @loomcore.LexError(_) =>
      return json_to_js(
        Json::object({
          "success": Json::boolean(false),
          "error": Json::string("LexError"),
        }),
      )
    error =>
      return json_to_js(
        Json::object({
          "success": Json::boolean(false),
          "error": Json::string(error.to_string()),
        }),
      )
  }
  json_to_js(
    Json::object({
      "success": Json::boolean(true),
      "root": proj_node_to_json(proj),
      "errors": Json::array(errors.map(Json::string)),
    }),
  )
}

///|
/// Parse text just to extract diagnostic errors (side-channel from the shared
/// parser's stream). Returns empty array on LexError.
fn get_or_empty_errors(
  source_id : @loomcore.SourceId,
  text : String,
) -> Array[String] raise {
  try {
    let (_, errors) = @jsx_proj.parse_to_proj_node(source_id, text)
    errors
  } catch {
    Failure::Failure(_) as failure => raise failure
    @loomcore.LexError(_) => []
    error => raise error
  }
}
