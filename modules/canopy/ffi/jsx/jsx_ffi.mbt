///| FFI surface for single-shot JSX parsing.

///|
fn jsx_attr_value_to_js(value : @jsx_ast.JsxAttrValue) -> @js.Any {
  match value {
    @jsx_ast.JsxAttrValue::StringLit(s) => @js.any(s)
    @jsx_ast.JsxAttrValue::ExprSpan(raw~) => {
      let obj = @js.object()
      obj.set("type", @js.any("expr-span"))
      obj.set("raw", @js.any(raw))
      obj
    }
    @jsx_ast.JsxAttrValue::Bare => {
      let obj = @js.object()
      obj.set("type", @js.any("bare"))
      obj
    }
  }
}

///|
fn jsx_attr_to_js(attr : @jsx_ast.JsxAttr) -> @js.Any {
  let obj = @js.object()
  obj.set("name", @js.any(attr.name))
  obj.set("value", jsx_attr_value_to_js(attr.value))
  obj
}

///|
fn kind_to_js(kind : @jsx_ast.JsxNode) -> @js.Any {
  let obj = @js.object()
  match kind {
    @jsx_ast.JsxNode::Root(children~) => {
      obj.set("tag", @js.any("Root"))
      obj.set("childrenCount", @js.any(children.length()))
    }
    @jsx_ast.JsxNode::Element(tag~, attrs~, children~) => {
      obj.set("tag", @js.any(tag))
      obj.set(
        "attrs",
        @js.any(
          FixedArray::makei(attrs.length(), i => jsx_attr_to_js(attrs[i])),
        ),
      )
      obj.set("childrenCount", @js.any(children.length()))
    }
    @jsx_ast.JsxNode::Fragment(children~) => {
      obj.set("tag", @js.any("Fragment"))
      obj.set("childrenCount", @js.any(children.length()))
    }
    @jsx_ast.JsxNode::Text(s) => {
      obj.set("tag", @js.any("Text"))
      obj.set("value", @js.any(s))
    }
    @jsx_ast.JsxNode::ExprSpan(raw~) => {
      obj.set("tag", @js.any("ExprSpan"))
      obj.set("value", @js.any(raw))
    }
    @jsx_ast.JsxNode::Error(s) => {
      obj.set("tag", @js.any("Error"))
      obj.set("value", @js.any(s))
    }
  }
  obj
}

///|
fn proj_node_to_js(node : @canopy_core.ProjNode[@jsx_ast.JsxNode]) -> @js.Any {
  let obj = @js.object()
  obj.set("nodeId", @js.any(node.node_id))
  obj.set("kindTag", @js.any(node.kind.kind_tag()))
  obj.set("kind", kind_to_js(node.kind))
  obj.set(
    "children",
    @js.any(
      FixedArray::makei(node.children.length(), i => {
        proj_node_to_js(node.children[i])
      }),
    ),
  )
  obj
}

///|
/// Parse JSX text and return the ProjNode tree as a plain JS object.
#export_name("parseJsx")
pub fn parse_jsx(source : @js.Any) -> @js.Any {
  if source.is_nullish() || source.type_of() != "string" {
    let res = @js.object()
    res.set("success", @js.any(false))
    res.set(
      "error",
      error_object_js("InvalidOptions", "source must be a string"),
    )
    return res
  }
  let text : String = source.cast()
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
  res.set("root", proj_node_to_js(proj))
  res.set("diagnostics", string_array_to_js(diagnostics))
  res
}
