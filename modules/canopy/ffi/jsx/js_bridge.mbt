///| JS boundary helpers, typed tree decoding, and session envelope builders.

///|
priv suberror SessionError {
  InvalidOptions(String)
  InvalidTree(String)
  BaseRevisionMismatch
  RevisionExhausted
  RenderInProgress
  SourceMismatch
  DryRunError(message~ : String, diagnostics~ : Array[String])
  DomApplyError(message~ : String, diagnostics~ : Array[String])
}

///|
fn SessionError::parts(self : SessionError) -> (String, String, Array[String]) {
  match self {
    InvalidOptions(message) => ("InvalidOptions", message, [])
    InvalidTree(message) => ("InvalidTree", message, [])
    BaseRevisionMismatch =>
      (
        "BaseRevisionMismatch",
        "candidate base revision does not match the session revision",
        [],
      )
    RevisionExhausted =>
      ("RevisionExhausted", "session revision is exhausted", [])
    RenderInProgress =>
      ("RenderInProgress", "a session render is already in progress", [])
    SourceMismatch =>
      ("SourceMismatch", "live parser source diverged during preview", [])
    DryRunError(message~, diagnostics~) => ("DryRunError", message, diagnostics)
    DomApplyError(message~, diagnostics~) =>
      ("DomApplyError", message, diagnostics)
  }
}

///|
/// Decode a typed JS projection tree (`{ kind: "element", tag, attrs, children }`
/// or `{ kind: "text", value }`) directly into `@canopy_core.ProjNode[@jsx_ast.JsxNode]`.
/// Text and attribute values stay typed and are never reparsed as JSX source.
fn js_tree_to_projection(
  tree : @js.Any,
) -> @canopy_core.ProjNode[@jsx_ast.JsxNode] raise SessionError {
  let counter = Ref(-2)
  let (root_ast, root_projection) = js_tree_node_to_projection(tree, counter)
  @canopy_core.ProjNode::ProjNode(
    @jsx_ast.JsxNode::Root(children=[root_ast]),
    0,
    0,
    0,
    [root_projection],
  )
}

///|
fn js_tree_node_to_projection(
  node : @js.Any,
  counter : Ref[Int32],
) -> (@jsx_ast.JsxNode, @canopy_core.ProjNode[@jsx_ast.JsxNode]) raise SessionError {
  if node.is_nullish() || node.type_of() != "object" || node.is_array() {
    raise InvalidTree("tree node must be a plain object")
  }
  let kind_val = node.get("kind")
  if kind_val.is_nullish() || kind_val.type_of() != "string" {
    raise InvalidTree("tree node 'kind' must be a string")
  }
  let kind : String = kind_val.cast()
  match kind {
    "text" => {
      let val = node.get("value")
      if val.is_nullish() || val.type_of() != "string" {
        raise InvalidTree("text node 'value' must be a string")
      }
      let text : String = val.cast()
      let node_id = counter.val
      counter.val = node_id - 1
      let ast = @jsx_ast.JsxNode::Text(text)
      (ast, @canopy_core.ProjNode::ProjNode(ast, 0, 0, node_id, []))
    }
    "element" => {
      let tag_val = node.get("tag")
      if tag_val.is_nullish() || tag_val.type_of() != "string" {
        raise InvalidTree("element node 'tag' must be a string")
      }
      let tag : String = tag_val.cast()
      let attrs_val = node.get("attrs")
      let jsx_attrs : Array[@jsx_ast.JsxAttr] = []
      if !attrs_val.is_nullish() {
        if !attrs_val.is_array() {
          raise InvalidTree("element 'attrs' must be an array")
        }
        let attrs_len : Int32 = attrs_val.get("length").cast()
        for i in 0..<attrs_len {
          let attr = attrs_val.at(i)
          if attr.is_nullish() || attr.type_of() != "object" || attr.is_array() {
            raise InvalidTree(
              "element attr must be an object with string 'name' and 'value'",
            )
          }
          let k = attr.get("name")
          let v = attr.get("value")
          if k.is_nullish() ||
            k.type_of() != "string" ||
            v.is_nullish() ||
            v.type_of() != "string" {
            raise InvalidTree(
              "element attr must be an object with string 'name' and 'value'",
            )
          }
          let name : String = k.cast()
          let value : String = v.cast()
          jsx_attrs.push(
            @jsx_ast.JsxAttr::JsxAttr(
              name~,
              value=@jsx_ast.JsxAttrValue::StringLit(value),
            ),
          )
        }
      }
      let node_id = counter.val
      counter.val = node_id - 1
      let children_val = node.get("children")
      let child_asts : Array[@jsx_ast.JsxNode] = []
      let child_projs : Array[@canopy_core.ProjNode[@jsx_ast.JsxNode]] = []
      if !children_val.is_nullish() {
        if !children_val.is_array() {
          raise InvalidTree("element 'children' must be an array")
        }
        let children_len : Int32 = children_val.get("length").cast()
        for i in 0..<children_len {
          let (c_ast, c_proj) = js_tree_node_to_projection(
            children_val.at(i),
            counter,
          )
          child_asts.push(c_ast)
          child_projs.push(c_proj)
        }
      }
      let ast = @jsx_ast.JsxNode::Element(
        tag~,
        attrs=ReadOnlyArray::from_array(jsx_attrs),
        children=ReadOnlyArray::from_array(child_asts),
      )
      (ast, @canopy_core.ProjNode::ProjNode(ast, 0, 0, node_id, child_projs))
    }
    _ => raise InvalidTree("unknown tree node kind: \{kind}")
  }
}

///|
fn string_array_to_js(items : Array[String]) -> @js.Any {
  @js.any(FixedArray::makei(items.length(), i => @js.any(items[i])))
}

///|
fn int32_array_to_js(items : Array[Int32]) -> @js.Any {
  @js.any(FixedArray::makei(items.length(), i => @js.any(items[i])))
}

///|
fn error_object_js(code : String, message : String) -> @js.Any {
  let err = @js.object()
  err.set("code", @js.any(code))
  err.set("message", @js.any(message))
  err
}

///|
fn api_error_js(code : String, message : String) -> @js.Any {
  let res = @js.object()
  res.set("success", @js.any(false))
  res.set("error", error_object_js(code, message))
  res
}

///|
fn is_dom_container(value : @js.Any) -> Bool {
  !value.is_nullish() &&
  value.type_of() == "object" &&
  !value.is_array() &&
  value.get("appendChild").is_function() &&
  value.get("insertBefore").is_function() &&
  !value.get("childNodes").is_nullish() &&
  !value.get("ownerDocument").is_nullish()
}

///|
fn session_ok_js(
  revision : Int32,
  mounted_ids : Array[Int32],
  diagnostics : Array[String],
) -> @js.Any {
  let obj = @js.object()
  obj.set("success", @js.any(true))
  obj.set("revision", @js.any(revision))
  obj.set("mountedIds", int32_array_to_js(mounted_ids))
  obj.set("diagnostics", string_array_to_js(diagnostics))
  obj
}

///|
fn session_err_js(
  revision : Int32,
  mounted_ids : Array[Int32],
  err : SessionError,
) -> @js.Any {
  let (code, message, diagnostics) = err.parts()
  let obj = @js.object()
  obj.set("success", @js.any(false))
  obj.set("revision", @js.any(revision))
  obj.set("mountedIds", int32_array_to_js(mounted_ids))
  obj.set("diagnostics", string_array_to_js(diagnostics))
  obj.set("error", error_object_js(code, message))
  obj
}
