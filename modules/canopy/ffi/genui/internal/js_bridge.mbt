///| JS/JSON boundary helpers, strict options validation, and JSX session protocol client.

///|
pub suberror OptionsError {
  OptionsError(String)
}

///|
/// Convert a MoonBit `Json` value directly into a plain JavaScript value
/// without an intermediate stringify/parse round-trip. `FixedArray` compiles
/// directly to a native JS `Array`.
pub fn json_to_js(json : Json) -> @js.Any {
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
/// Convert a plain JavaScript value directly into a MoonBit `Json` value
/// without an intermediate stringify/parse round-trip, rejecting non-JSON
/// values (functions, symbols, bigints, NaN, Infinity).
pub fn js_to_json(
  value : @js.Any,
  label~ : String = "value",
) -> Json raise OptionsError {
  if value.is_nullish() {
    return Json::null()
  }
  match value.type_of() {
    "boolean" => Json::boolean(value.cast())
    "number" => {
      let num : Double = value.cast()
      if num.is_nan() || num.is_inf() {
        raise OptionsError(label + " must contain only finite JSON numbers")
      }
      Json::number(num)
    }
    "string" => Json::string(value.cast())
    "object" =>
      if value.is_array() {
        let len : Int32 = value.get("length").cast()
        let items : Array[Json] = []
        for i in 0..<len {
          items.push(js_to_json(value.at(i), label~))
        }
        Json::array(items)
      } else {
        let fields : Map[String, Json] = Map([])
        for key in value.keys() {
          let prop = value.get(key)
          if prop.type_of() != "undefined" {
            fields[key] = js_to_json(prop, label~)
          }
        }
        Json::object(fields)
      }
    _ => raise OptionsError(label + " must be a JSON-compatible value")
  }
}

///|
pub fn js_require_object(
  value : @js.Any,
  label : String,
) -> @js.Any raise OptionsError {
  if value.is_nullish() || value.type_of() != "object" || value.is_array() {
    raise OptionsError(label + " must be a plain object")
  }
  value
}

///|
pub fn js_require_prop(
  obj : @js.Any,
  key : String,
) -> @js.Any raise OptionsError {
  let value = obj.get(key)
  if value.is_nullish() {
    raise OptionsError("missing required option '" + key + "'")
  }
  value
}

///|
pub fn parse_js_int32(value : @js.Any) -> Int32? {
  if value.is_nullish() || value.type_of() != "number" {
    return None
  }
  let num : Double = value.cast()
  if num != num.trunc() || num < -2147483648.0 || num > 2147483647.0 {
    return None
  }
  Some(num.to_int())
}

///|
pub fn js_require_int(obj : @js.Any, key : String) -> Int32 raise OptionsError {
  let value = js_require_prop(obj, key)
  if value.type_of() != "number" {
    raise OptionsError("option '" + key + "' must be an integer")
  }
  match parse_js_int32(value) {
    Some(n) => n
    None => raise OptionsError("option '" + key + "' must be a 32-bit integer")
  }
}

///|
pub fn js_require_string(
  obj : @js.Any,
  key : String,
) -> String raise OptionsError {
  let value = js_require_prop(obj, key)
  if value.type_of() != "string" {
    raise OptionsError("option '" + key + "' must be a string")
  }
  value.cast()
}

///|
pub fn js_require_string_array(
  obj : @js.Any,
  key : String,
) -> Array[String] raise OptionsError {
  let value = js_require_prop(obj, key)
  if !value.is_array() {
    raise OptionsError("option '" + key + "' must be an array of strings")
  }
  let len : Int32 = value.get("length").cast()
  let items : Array[String] = []
  for i in 0..<len {
    let item = value.at(i)
    if item.is_nullish() || item.type_of() != "string" {
      raise OptionsError("option '" + key + "' elements must be strings")
    }
    items.push(item.cast())
  }
  items
}

///|
/// Client handle to a JSX session exposing the public `{ inspect, commitTree }`
/// protocol created by `@moonbit/crdt-jsx`'s `createSession`.
pub(all) struct SessionHandle {
  raw : @js.Any
}

///|
pub(all) enum SessionSnapshot {
  Open(revision~ : Int32, mounted_ids~ : Array[Int32])
  Closed
  Invalid(String)
}

///|
/// Lightweight outcome of committing a candidate through a `SessionHandle`.
/// Preserves the raw JS result object from `commitTree` verbatim so callers
/// never deserialize and re-encode `mountedIds` or `diagnostics`.
pub(all) enum CommitOutcome {
  Committed(revision~ : Int32, raw~ : @js.Any)
  Rejected(code~ : String, message~ : String, raw~ : @js.Any)
}

///|
pub fn CommitOutcome::raw(self : CommitOutcome) -> @js.Any {
  match self {
    Committed(raw~, ..) | Rejected(raw~, ..) => raw
  }
}

///|
pub fn extract_session_handle(
  handle : @js.Any,
) -> SessionHandle raise OptionsError {
  if handle.is_nullish() ||
    handle.type_of() != "object" ||
    !handle.get("inspect").is_function() ||
    !handle.get("commitTree").is_function() {
    raise OptionsError(
      "session must be a valid handle created by createSession",
    )
  }
  { raw: handle, }
}

///|
fn parse_js_int32_array(value : @js.Any) -> Array[Int32]? {
  if value.is_nullish() || !value.is_array() {
    return None
  }
  let len : Int32 = value.get("length").cast()
  let items : Array[Int32] = []
  for i in 0..<len {
    guard parse_js_int32(value.at(i)) is Some(item) else { return None }
    items.push(item)
  }
  Some(items)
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
pub fn error_object_js(code : String, message : String) -> @js.Any {
  let err = @js.object()
  err.set("code", @js.any(code))
  err.set("message", @js.any(message))
  err
}

///|
pub fn api_error_js(code : String, message : String) -> @js.Any {
  let result = @js.object()
  result.set("success", @js.any(false))
  result.set("error", error_object_js(code, message))
  result
}

///|
pub fn session_error_js(
  revision : Int32,
  mounted_ids : Array[Int32],
  diagnostics : Array[String],
  code : String,
  message : String,
) -> @js.Any {
  let result = @js.object()
  result.set("success", @js.any(false))
  result.set("revision", @js.any(revision))
  result.set("mountedIds", int32_array_to_js(mounted_ids))
  result.set("diagnostics", string_array_to_js(diagnostics))
  result.set("error", error_object_js(code, message))
  result
}

///|
pub fn closed_session_error_js() -> @js.Any {
  session_error_js(0, [], [], "SessionClosed", "session is closed")
}

///|
pub fn session_protocol_error_js(message : String) -> @js.Any {
  session_error_js(0, [], [], "SessionProtocolError", message)
}

///|
fn protocol_rejected(message : String) -> CommitOutcome {
  Rejected(
    code="SessionProtocolError",
    message~,
    raw=session_protocol_error_js(message),
  )
}

///|
pub fn SessionHandle::inspect(self : SessionHandle) -> SessionSnapshot {
  let snap = self.raw.call("inspect", [])
  if snap.is_nullish() || snap.type_of() != "object" || snap.is_array() {
    return Invalid("session inspect returned invalid snapshot")
  }
  let closed_val = snap.get("closed")
  if closed_val.is_nullish() || closed_val.type_of() != "boolean" {
    return Invalid("session inspect snapshot missing boolean 'closed'")
  }
  let closed : Bool = closed_val.cast()
  if closed {
    Closed
  } else {
    guard parse_js_int32(snap.get("revision")) is Some(revision) else {
      return Invalid(
        "session inspect snapshot missing 32-bit integer 'revision'",
      )
    }
    guard parse_js_int32_array(snap.get("mountedIds")) is Some(mounted_ids) else {
      return Invalid(
        "session inspect snapshot missing integer array 'mountedIds'",
      )
    }
    Open(revision~, mounted_ids~)
  }
}

///|
pub fn SessionHandle::commit_candidate(
  self : SessionHandle,
  base_revision : @cognition_genui.GenerativeUiRevision,
  candidate : @cognition_genui.GenerativeUiCandidate,
) -> CommitOutcome {
  let tree = candidate_to_js_tree(candidate)
  let raw = self.raw.call("commitTree", [@js.any(base_revision.to_int()), tree])
  if raw.is_nullish() || raw.type_of() != "object" || raw.is_array() {
    return protocol_rejected("session commitTree returned invalid result")
  }
  let success_val = raw.get("success")
  if success_val.is_nullish() || success_val.type_of() != "boolean" {
    return protocol_rejected(
      "session commitTree result missing boolean 'success'",
    )
  }
  let success : Bool = success_val.cast()
  if success {
    guard parse_js_int32(raw.get("revision")) is Some(revision) else {
      return protocol_rejected(
        "session commitTree result missing 32-bit integer 'revision'",
      )
    }
    Committed(revision~, raw~)
  } else {
    let err_val = raw.get("error")
    if err_val.is_nullish() ||
      err_val.type_of() != "object" ||
      err_val.is_array() {
      return protocol_rejected(
        "session commitTree failure missing 'error' object",
      )
    }
    let code_val = err_val.get("code")
    let msg_val = err_val.get("message")
    if code_val.is_nullish() ||
      code_val.type_of() != "string" ||
      msg_val.is_nullish() ||
      msg_val.type_of() != "string" {
      return protocol_rejected(
        "session commitTree failure missing string 'error.code' or 'error.message'",
      )
    }
    Rejected(code=code_val.cast(), message=msg_val.cast(), raw~)
  }
}
