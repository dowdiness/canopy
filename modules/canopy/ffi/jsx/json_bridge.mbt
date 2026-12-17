///| Shared JS/JSON boundary types for the JSX FFI library.

///|
/// Convert a MoonBit `Json` value into a plain JavaScript object/value.
/// Using `JSON.parse(json.stringify())` guarantees exact JSON semantics with
/// zero MoonBit internal runtime tags leaking into JavaScript callers.
fn json_to_js(json : Json) -> @js.Any {
  @js.parse(json.stringify())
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
  schema_version : Int32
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
    "schema_version": Json(self.schema_version),
    "success": Json(self.success),
    "revision": Json(self.revision),
    "mounted_ids": Json(self.mounted_ids),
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
    schema_version: 1,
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
    schema_version: 1,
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
