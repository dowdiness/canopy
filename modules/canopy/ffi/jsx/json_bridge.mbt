///| JS/JSON boundary helpers, typed tree decoding, and session result types.

///|
/// Convert a MoonBit `Json` value directly into a plain JavaScript value
/// without an intermediate stringify/parse round-trip. `FixedArray` compiles
/// directly to a native JS `Array`.
fn json_to_js(json : Json) -> @js.Any {
  match json {
    Json::Null => @js.null_()
    Json::True => @js.any(true)
    Json::False => @js.any(false)
    Json::Number(value, ..) => @js.any(value)
    Json::String(value) => @js.any(value)
    Json::Array(items) =>
      @js.any(FixedArray::makei(items.length(), i => json_to_js(items[i])))
    Json::Object(fields) => {
      let obj = @js.object()
      fields.each((key, value) => obj.set(key, json_to_js(value)))
      obj
    }
  }
}

///|
/// Decode a typed JS projection tree (`{ kind: "element", tag, attrs, children }`
/// or `{ kind: "text", value }`) directly into `@canopy_core.ProjNode[@jsx_ast.JsxNode]`.
/// Text and attribute values stay typed and are never reparsed as JSX source.
fn js_tree_to_projection(
  tree : @js.Any,
) -> @canopy_core.ProjNode[@jsx_ast.JsxNode]? {
  let counter = Ref(-2)
  match js_tree_node_to_projection(tree, counter) {
    Some((root_ast, root_projection)) =>
      Some(
        @canopy_core.ProjNode::ProjNode(
          @jsx_ast.JsxNode::Root(children=[root_ast]),
          0,
          0,
          0,
          [root_projection],
        ),
      )
    None => None
  }
}

///|
fn js_tree_node_to_projection(
  node : @js.Any,
  counter : Ref[Int32],
) -> (@jsx_ast.JsxNode, @canopy_core.ProjNode[@jsx_ast.JsxNode])? {
  if node.is_nullish() || node.type_of() != "object" || node.is_array() {
    return None
  }
  let kind_val = node.get("kind")
  if kind_val.is_nullish() || kind_val.type_of() != "string" {
    return None
  }
  let kind : String = kind_val.cast()
  match kind {
    "text" => {
      let val = node.get("value")
      if val.is_nullish() || val.type_of() != "string" {
        return None
      }
      let text : String = val.cast()
      let node_id = counter.val
      counter.val = node_id - 1
      let ast = @jsx_ast.JsxNode::Text(text)
      Some((ast, @canopy_core.ProjNode::ProjNode(ast, 0, 0, node_id, [])))
    }
    "element" => {
      let tag_val = node.get("tag")
      if tag_val.is_nullish() || tag_val.type_of() != "string" {
        return None
      }
      let tag : String = tag_val.cast()
      let attrs_val = node.get("attrs")
      let jsx_attrs : Array[@jsx_ast.JsxAttr] = []
      if !attrs_val.is_nullish() {
        if !attrs_val.is_array() {
          return None
        }
        let attrs_len : Int32 = attrs_val.get("length").cast()
        for i in 0..<attrs_len {
          let pair = attrs_val.at(i)
          if pair.is_nullish() || !pair.is_array() {
            return None
          }
          let pair_len : Int32 = pair.get("length").cast()
          if pair_len != 2 {
            return None
          }
          let k = pair.at(0)
          let v = pair.at(1)
          if k.is_nullish() ||
            k.type_of() != "string" ||
            v.is_nullish() ||
            v.type_of() != "string" {
            return None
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
          return None
        }
        let children_len : Int32 = children_val.get("length").cast()
        for i in 0..<children_len {
          match js_tree_node_to_projection(children_val.at(i), counter) {
            Some((c_ast, c_proj)) => {
              child_asts.push(c_ast)
              child_projs.push(c_proj)
            }
            None => return None
          }
        }
      }
      let ast = @jsx_ast.JsxNode::Element(
        tag~,
        attrs=jsx_attrs,
        children=child_asts,
      )
      Some(
        (ast, @canopy_core.ProjNode::ProjNode(ast, 0, 0, node_id, child_projs)),
      )
    }
    _ => None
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
#valtype
priv struct JsxSessionError {
  code : String
  message : String
}

///|
priv struct JsxSessionResult {
  success : Bool
  revision : Int32
  mounted_ids : Array[Int32]
  diagnostics : Array[String]
  error : JsxSessionError?
}

///|
fn JsxSessionResult::ok(
  revision : Int32,
  mounted_ids : Array[Int32],
  diagnostics : Array[String],
) -> JsxSessionResult {
  {
    success: true,
    revision,
    mounted_ids: mounted_ids.copy(),
    diagnostics,
    error: None,
  }
}

///|
fn JsxSessionResult::err(
  revision : Int32,
  mounted_ids : Array[Int32],
  diagnostics : Array[String],
  code : String,
  message : String,
) -> JsxSessionResult {
  {
    success: false,
    revision,
    mounted_ids: mounted_ids.copy(),
    diagnostics,
    error: Some({ code, message, }),
  }
}

///|
fn JsxSessionResult::to_js(self : JsxSessionResult) -> @js.Any {
  let obj = @js.object()
  obj.set("success", @js.any(self.success))
  obj.set("revision", @js.any(self.revision))
  obj.set("mountedIds", int32_array_to_js(self.mounted_ids))
  obj.set("diagnostics", string_array_to_js(self.diagnostics))
  match self.error {
    Some(error) => obj.set("error", error_object_js(error.code, error.message))
    None => ()
  }
  obj
}
