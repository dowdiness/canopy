///|
/// What a person chooses when creating a token.
pub struct TokenRequest {
  name : String
  scope : @access.Scope
  expires_in_days : Int32
}

///|
const MAX_NAME_CHARS : Int32 = 64

///|
const MAX_DAYS : Double = 365.0

///|
pub fn TokenRequest::read(body : Json) -> TokenRequest? {
  guard body is Object(fields) &&
    fields.length() == 3 &&
    fields
    is {
      "name": String(typed_name),
      "scope": String(scope),
      "expiresInDays": Number(days, ..),
      ..
    } &&
    read_scope(scope) is Some(scope) else {
    return None
  }
  let name = typed_name.trim().to_owned()
  guard !name.is_empty() &&
    name.char_length() <= MAX_NAME_CHARS &&
    !name.iter().any(c => c.is_control()) &&
    days >= 1.0 &&
    days <= MAX_DAYS &&
    @double.floor(days) == days else {
    return None
  }
  Some({ name, scope, expires_in_days: days.to_int(), })
}

///|
pub fn scope_name(scope : @access.Scope) -> String {
  match scope {
    Read => "read"
    ReadWrite => "read_write"
  }
}

///|
fn read_scope(name : String) -> @access.Scope? {
  match name {
    "read" => Some(Read)
    "read_write" => Some(ReadWrite)
    _ => None
  }
}
