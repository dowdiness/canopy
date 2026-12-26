///| JS boundary helpers, PolicyTable decoding, structured diagnostics, and envelope builders.

///|
priv suberror SessionError {
  InvalidOptions(String)
  InvalidTree(String)
  BaseRevisionMismatch
  RevisionExhausted
  RenderInProgress
  VerificationFailed(diagnostics~ : ReadOnlyArray[@jsx_session.JsxDiagnostic])
  DryRunError(
    message~ : String,
    diagnostics~ : ReadOnlyArray[@jsx_session.JsxDiagnostic],
  )
  DomApplyError(
    message~ : String,
    diagnostics~ : ReadOnlyArray[@jsx_session.JsxDiagnostic],
  )
}

///|
fn SessionError::parts(
  self : SessionError,
) -> (String, String, ReadOnlyArray[@jsx_session.JsxDiagnostic]) {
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
    VerificationFailed(diagnostics~) =>
      ("VerificationFailed", "JSX verification failed", diagnostics)
    DryRunError(message~, diagnostics~) => ("DryRunError", message, diagnostics)
    DomApplyError(message~, diagnostics~) =>
      ("DomApplyError", message, diagnostics)
  }
}

///|
fn map_engine_error(err : @jsx_session.SessionError) -> SessionError {
  match err {
    @jsx_session.InvalidSource(message) => InvalidOptions(message)
    @jsx_session.BaseRevisionMismatch(..) => BaseRevisionMismatch
    @jsx_session.RevisionExhausted => RevisionExhausted
    @jsx_session.VerificationFailed(diagnostics~) =>
      VerificationFailed(diagnostics~)
    @jsx_session.DryRunFailed(message~, diagnostics~) =>
      DryRunError(message~, diagnostics~)
    @jsx_session.SinkFailure(message~, diagnostics~) =>
      DomApplyError(message~, diagnostics~)
    @jsx_session.SessionError::.. =>
      DomApplyError(message="unexpected session engine error", diagnostics=[])
  }
}

///|
fn decode_string_array_opt(
  obj : @js.Any,
  key : String,
  fallback : ReadOnlyArray[String],
) -> ReadOnlyArray[String] raise SessionError {
  let val = obj.get(key)
  if val.is_nullish() {
    return fallback
  }
  if !val.is_array() {
    raise InvalidOptions("policy.'\{key}' must be an array of strings")
  }
  let len : Int32 = val.get("length").cast()
  let out : Array[String] = []
  for i in 0..<len {
    let item = val.at(i)
    if item.is_nullish() || item.type_of() != "string" {
      raise InvalidOptions("policy.'\{key}' entries must be strings")
    }
    out.push((item.cast() : String))
  }
  ReadOnlyArray::from_array(out)
}

///|
fn decode_bool_opt(
  obj : @js.Any,
  key : String,
  fallback : Bool,
) -> Bool raise SessionError {
  let val = obj.get(key)
  if val.is_nullish() {
    return fallback
  }
  if val.type_of() != "boolean" {
    raise InvalidOptions("policy.'\{key}' must be a boolean")
  }
  val.cast()
}

///|
fn js_policy_to_table(
  value : @js.Any,
) -> @jsx_session.Policy raise SessionError {
  let base = @jsx_session.Policy()
  if value.is_nullish() {
    return base
  }
  if value.type_of() != "object" || value.is_array() {
    raise InvalidOptions("option 'policy' must be a plain object")
  }
  @jsx_session.Policy(
    allowed_tags=decode_string_array_opt(
      value,
      "allowedTags",
      base.allowed_tags,
    ),
    allowed_attrs=decode_string_array_opt(
      value,
      "allowedAttrs",
      base.allowed_attrs,
    ),
    url_attrs=decode_string_array_opt(value, "urlAttrs", base.url_attrs),
    allowed_url_schemes=decode_string_array_opt(
      value,
      "allowedUrlSchemes",
      base.allowed_url_schemes,
    ),
    allow_relative_urls=decode_bool_opt(
      value,
      "allowRelativeUrls",
      base.allow_relative_urls,
    ),
    allow_protocol_relative_urls=decode_bool_opt(
      value,
      "allowProtocolRelativeUrls",
      base.allow_protocol_relative_urls,
    ),
    allow_data_attrs=decode_bool_opt(
      value,
      "allowDataAttrs",
      base.allow_data_attrs,
    ),
    allow_expr_attrs=decode_bool_opt(
      value,
      "allowExprAttrs",
      base.allow_expr_attrs,
    ),
    allow_expr_children=decode_bool_opt(
      value,
      "allowExprChildren",
      base.allow_expr_children,
    ),
  )
}

///|
fn js_mode_to_verification_mode(
  value : @js.Any,
) -> @jsx_session.VerificationMode raise SessionError {
  if value.is_nullish() {
    return @jsx_session.Strict
  }
  if value.type_of() != "string" {
    raise InvalidOptions(
      "option 'mode' must be 'strict', 'delta', or 'streaming'",
    )
  }
  let s : String = value.cast()
  match s {
    "strict" => @jsx_session.Strict
    "delta" => @jsx_session.Delta
    "streaming" => @jsx_session.Streaming
    _ =>
      raise InvalidOptions(
        "option 'mode' must be 'strict', 'delta', or 'streaming'",
      )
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
fn diagnostic_to_js(diag : @jsx_session.JsxDiagnostic) -> @js.Any {
  let obj = @js.object()
  obj.set("code", @js.any(diag.code))
  obj.set("severity", @js.any(diag.severity.to_string()))
  obj.set("line", @js.any(diag.line))
  obj.set("column", @js.any(diag.column))
  obj.set("spanStart", @js.any(diag.span_start))
  obj.set("spanEnd", @js.any(diag.span_end))
  obj.set("message", @js.any(diag.message))
  obj.set("path", @js.any(diag.path))
  if diag.hint is Some(h) {
    obj.set("hint", @js.any(h))
  }
  obj
}

///|
fn diagnostics_to_js(
  items : ReadOnlyArray[@jsx_session.JsxDiagnostic],
) -> @js.Any {
  @js.any(FixedArray::makei(items.length(), i => diagnostic_to_js(items[i])))
}

///|
fn int32_array_to_js(items : ReadOnlyArray[Int32]) -> @js.Any {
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
  mounted_ids : ReadOnlyArray[Int32],
  diagnostics : ReadOnlyArray[@jsx_session.JsxDiagnostic],
) -> @js.Any {
  let obj = @js.object()
  obj.set("success", @js.any(true))
  obj.set("revision", @js.any(revision))
  obj.set("mountedIds", int32_array_to_js(mounted_ids))
  obj.set("diagnostics", diagnostics_to_js(diagnostics))
  obj
}

///|
fn session_err_js(
  revision : Int32,
  mounted_ids : ReadOnlyArray[Int32],
  err : SessionError,
) -> @js.Any {
  let (code, message, diagnostics) = err.parts()
  let obj = @js.object()
  obj.set("success", @js.any(false))
  obj.set("revision", @js.any(revision))
  obj.set("mountedIds", int32_array_to_js(mounted_ids))
  obj.set("diagnostics", diagnostics_to_js(diagnostics))
  obj.set("error", error_object_js(code, message))
  obj
}
