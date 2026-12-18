///| JS/JSON boundary helpers, strict options validation, and cross-bundle JSX session bridge client.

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
/// without an intermediate stringify/parse round-trip.
pub fn js_to_json(value : @js.Any) -> Json {
  if value.is_nullish() {
    return Json::null()
  }
  match value.type_of() {
    "boolean" => Json::boolean(value.cast())
    "number" => Json::number(value.cast())
    "string" => Json::string(value.cast())
    "object" =>
      if value.is_array() {
        let len : Int32 = value.get("length").cast()
        let items : Array[Json] = Array::makei(len, i => js_to_json(value.at(i)))
        Json::array(items)
      } else {
        let fields : Map[String, Json] = Map([])
        for key in value.keys() {
          let prop = value.get(key)
          if prop.type_of() != "undefined" {
            fields[key] = js_to_json(prop)
          }
        }
        Json::object(fields)
      }
    _ => Json::null()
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
pub fn js_require_int(obj : @js.Any, key : String) -> Int32 raise OptionsError {
  let value = js_require_prop(obj, key)
  if value.type_of() != "number" {
    raise OptionsError("option '" + key + "' must be an integer")
  }
  let num : Double = value.cast()
  if num != num.trunc() || num < -2147483648.0 || num > 2147483647.0 {
    raise OptionsError("option '" + key + "' must be a 32-bit integer")
  }
  num.to_int()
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
pub fn js_action_ok() -> @js.Any {
  let result = @js.object()
  result.set("success", @js.any(true))
  result
}

///|
pub fn js_action_err(message : String) -> @js.Any {
  let result = @js.object()
  result.set("success", @js.any(false))
  result.set("error", @js.any(message))
  result
}

///|
extern "js" fn js_symbol_for(key : String) -> @js.Any =
  #|(key) => Symbol.for(key)

///|
extern "js" fn js_get_symbol(obj : @js.Any, sym : @js.Any) -> @js.Any =
  #|(o, s) => (o != null && typeof o === "object") ? o[s] : undefined

///|
let session_bridge_symbol : @js.Any = js_symbol_for(
  "canopy.jsx.session.bridge.v1",
)

///|
/// Handle to a `@moonbit/crdt-jsx` session's cross-bundle bridge.
pub(all) struct SessionBridge {
  raw : @js.Any
}

///|
pub(all) enum SessionSnapshot {
  Live(revision~ : Int32, mounted_ids~ : Array[String])
  Disposed
}

///|
pub fn extract_session_bridge(
  handle : @js.Any,
) -> SessionBridge raise OptionsError {
  let bridge = js_get_symbol(handle, session_bridge_symbol)
  if bridge.is_nullish() ||
    bridge.type_of() != "object" ||
    !bridge.get("inspect").is_function() ||
    !bridge.get("commitTree").is_function() {
    raise OptionsError(
      "session must be a valid handle created by createSession",
    )
  }
  { raw: bridge, }
}

///|
fn js_string_array(value : @js.Any) -> Array[String] {
  if value.is_nullish() || !value.is_array() {
    return []
  }
  let len : Int32 = value.get("length").cast()
  let items : Array[String] = []
  for i in 0..<len {
    let item = value.at(i)
    if !item.is_nullish() && item.type_of() == "string" {
      items.push(item.cast())
    }
  }
  items
}

///|
pub fn SessionBridge::inspect(self : SessionBridge) -> SessionSnapshot {
  let snap = self.raw.call("inspect", [])
  if snap.is_nullish() || snap.type_of() != "object" {
    return Disposed
  }
  let disposed : Bool = snap.get("disposed").cast()
  if disposed {
    Disposed
  } else {
    let revision : Int32 = snap.get("revision").cast()
    let mounted_ids = js_string_array(snap.get("mountedIds"))
    Live(revision~, mounted_ids~)
  }
}

///|
pub fn SessionBridge::commit_candidate(
  self : SessionBridge,
  base_revision : @cognition_genui.GenerativeUiRevision,
  candidate : @cognition_genui.GenerativeUiCandidate,
) -> SessionResult {
  let tree = candidate_to_js_tree(candidate)
  let raw = self.raw.call("commitTree", [@js.any(base_revision.to_int()), tree])
  SessionResult::from_js(raw)
}

///|
#valtype
#derive(ToJson)
pub(all) struct SessionError {
  code : String
  message : String
}

///|
pub(all) struct SessionResult {
  success : Bool
  revision : Int32
  mounted_ids : Array[String]
  diagnostics : Array[String]
  error : SessionError?
}

///|
pub impl ToJson for SessionResult with fn to_json(self) {
  let error_json = match self.error {
    Some(error) => ToJson::to_json(error)
    None => Json::null()
  }
  Json::object({
    "success": Json(self.success),
    "revision": Json(self.revision),
    "mountedIds": Json(self.mounted_ids),
    "diagnostics": Json(self.diagnostics),
    "error": error_json,
  })
}

///|
pub fn SessionResult::err(
  revision : Int32,
  mounted_ids : Array[String],
  diagnostics : Array[String],
  code : String,
  message : String,
) -> SessionResult {
  {
    success: false,
    revision,
    mounted_ids,
    diagnostics,
    error: Some({ code, message, }),
  }
}

///|
pub fn disposed_session_result() -> SessionResult {
  SessionResult::err(0, [], [], "DisposedSession", "session has been disposed")
}

///|
pub fn SessionResult::to_js(self : SessionResult) -> @js.Any {
  json_to_js(ToJson::to_json(self))
}

///|
pub fn SessionResult::from_js(raw : @js.Any) -> SessionResult {
  if raw.is_nullish() || raw.type_of() != "object" {
    return SessionResult::err(
      0,
      [],
      [],
      "BridgeError",
      "session bridge returned invalid result",
    )
  }
  let success : Bool = raw.get("success").cast()
  let revision : Int32 = raw.get("revision").cast()
  let mounted_ids = js_string_array(raw.get("mountedIds"))
  let diagnostics = js_string_array(raw.get("diagnostics"))
  let err_val = raw.get("error")
  let error : SessionError? = if err_val.is_nullish() ||
    err_val.type_of() != "object" {
    None
  } else {
    let code : String = err_val.get("code").cast()
    let message : String = err_val.get("message").cast()
    Some({ code, message, })
  }
  { success, revision, mounted_ids, diagnostics, error, }
}
