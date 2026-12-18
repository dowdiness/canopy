///| Shared JS/JSON boundary helpers, strict options validation, and session result types.

///|
priv suberror OptionsError {
  OptionsError(String)
}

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
/// Convert a plain JavaScript value directly into a MoonBit `Json` value
/// without an intermediate stringify/parse round-trip.
fn js_to_json(value : @js.Any) -> Json {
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
fn js_require_object(
  value : @js.Any,
  label : String,
) -> @js.Any raise OptionsError {
  if value.is_nullish() || value.type_of() != "object" || value.is_array() {
    raise OptionsError(label + " must be a plain object")
  }
  value
}

///|
fn js_require_prop(obj : @js.Any, key : String) -> @js.Any raise OptionsError {
  let value = obj.get(key)
  if value.is_nullish() {
    raise OptionsError("missing required option '" + key + "'")
  }
  value
}

///|
fn js_require_int(obj : @js.Any, key : String) -> Int32 raise OptionsError {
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
fn js_require_string(obj : @js.Any, key : String) -> String raise OptionsError {
  let value = js_require_prop(obj, key)
  if value.type_of() != "string" {
    raise OptionsError("option '" + key + "' must be a string")
  }
  value.cast()
}

///|
fn js_require_string_array(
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
fn js_action_ok() -> @js.Any {
  let result = @js.object()
  result.set("success", @js.any(true))
  result
}

///|
fn js_action_err(message : String) -> @js.Any {
  let result = @js.object()
  result.set("success", @js.any(false))
  result.set("error", @js.any(message))
  result
}

///|
/// Private, non-enumerable JS Symbol key storing the internal `JsxSession`
/// on a public JS session handle so decoupled modules (`createAsyncDriver`,
/// `commitFeasibility`) can accept a `session` handle without global maps
/// or coupling study/driver methods onto `JsxSession`.
extern "js" fn js_new_symbol(description : String) -> @js.Any =
  #|(desc) => Symbol(desc)

///|
extern "js" fn js_define_hidden(
  obj : @js.Any,
  sym : @js.Any,
  value : @js.Any,
) -> Unit =
  #|(o, s, v) => { Object.defineProperty(o, s, { value: v, enumerable: false, configurable: false, writable: false }); }

///|
extern "js" fn js_get_symbol(obj : @js.Any, sym : @js.Any) -> @js.Any =
  #|(o, s) => (o != null && typeof o === "object") ? o[s] : undefined

///|
let session_internal_symbol : @js.Any = js_new_symbol("canopy.jsx.session")

///|
fn attach_session_internal(handle : @js.Any, session : JsxSession) -> Unit {
  js_define_hidden(handle, session_internal_symbol, @js.any(session))
}

///|
fn extract_session_internal(handle : @js.Any) -> JsxSession raise OptionsError {
  let raw = js_get_symbol(handle, session_internal_symbol)
  if raw.is_nullish() {
    raise OptionsError(
      "session must be a valid handle created by createSession",
    )
  }
  raw.cast()
}

///|
#valtype
#derive(ToJson)
priv struct JsxSessionError {
  code : String
  message : String
}

///|
priv struct JsxSessionResult {
  success : Bool
  revision : Int32
  mounted_ids : Array[String]
  diagnostics : Array[String]
  error : JsxSessionError?
}

///|
impl ToJson for JsxSessionResult with fn to_json(self) {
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
fn JsxSessionResult::ok(
  revision : Int32,
  mounted_ids : Array[Int32],
  diagnostics : Array[String],
) -> JsxSessionResult {
  {
    success: true,
    revision,
    mounted_ids: mounted_ids.map(id => id.to_string()),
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
    mounted_ids: mounted_ids.map(id => id.to_string()),
    diagnostics,
    error: Some({ code, message, }),
  }
}

///|
fn JsxSessionResult::to_js(self : JsxSessionResult) -> @js.Any {
  json_to_js(ToJson::to_json(self))
}
