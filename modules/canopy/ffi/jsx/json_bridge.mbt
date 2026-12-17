///| Shared JS/JSON boundary helpers and session result types for the JSX FFI library.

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
fn js_read_int(obj : @js.Any, key : String) -> Int32 {
  let value = obj.get(key)
  if value.is_nullish() {
    0
  } else {
    value.cast()
  }
}

///|
fn js_read_string(obj : @js.Any, key : String) -> String {
  let value = obj.get(key)
  if value.is_nullish() {
    ""
  } else {
    value.cast()
  }
}

///|
fn js_read_string_array(obj : @js.Any, key : String) -> Array[String] {
  let value = obj.get(key)
  if value.is_nullish() || !value.is_array() {
    return []
  }
  let len : Int32 = value.get("length").cast()
  Array::makei(len, i => {
    let item = value.at(i)
    if item.is_nullish() {
      ""
    } else {
      item.cast()
    }
  })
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
