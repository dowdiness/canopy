///|
fn valid_uuid(value : String) -> Bool {
  guard value.length() == 36 else { return false }
  for i in 0..<36 {
    if i == 8 || i == 13 || i == 18 || i == 23 {
      guard value[i] == '-' else { return false }
    } else {
      guard value[i] is ('0'..<='9' | 'a'..<='f' | 'A'..<='F') else {
        return false
      }
    }
  }
  value[14] is ('1'..<='8') && value[19] is ('8' | '9' | 'a' | 'b' | 'A' | 'B')
}

///|
#derive(Eq, Compare, Debug)
pub struct BaseRevision(Double)

///|
pub fn BaseRevision::zero() -> BaseRevision {
  BaseRevision(0.0)
}

///|
pub fn BaseRevision::from_saved(rev : SavedRevision) -> BaseRevision {
  BaseRevision(rev.value())
}

///|
pub fn BaseRevision::parse(value : Double) -> BaseRevision raise InvalidValue {
  guard value >= 0.0 &&
    value <= 9007199254740991.0 &&
    @double.floor(value) == value else {
    raise InvalidRevision
  }
  BaseRevision(value)
}

///|
pub fn BaseRevision::value(self : Self) -> Double {
  self.0
}

///|
pub impl @json.ToJson for BaseRevision with fn to_json(self) {
  Json::number(self.0)
}

///|
pub impl @json.FromJson for BaseRevision with fn from_json(json, path) {
  match json {
    Json::Number(n, ..) =>
      BaseRevision::parse(n) catch {
        _ => raise @json.JsonDecodeError((path, "invalid base revision"))
      }
    _ => raise @json.JsonDecodeError((path, "expected number for BaseRevision"))
  }
}

///|
pub(all) suberror InvalidValue {
  InvalidDocumentId
  InvalidAccountId
  InvalidOperationId
  InvalidRevision
  InvalidChangeTime
  InvalidDocumentPath
}

///|
#derive(Eq, Hash, Debug)
pub struct DocumentId(String)

///|
pub fn DocumentId::parse(value : String) -> DocumentId raise InvalidValue {
  guard valid_uuid(value) else { raise InvalidDocumentId }
  DocumentId(value.to_lower())
}

///|
pub fn DocumentId::value(self : Self) -> String {
  self.0
}

///|
pub impl Show for DocumentId with fn output(self, logger) {
  logger.write_string(self.0)
}

///|
pub impl Compare for DocumentId with fn compare(self, other) {
  self.0.compare(other.0)
}

///|
pub impl @json.ToJson for DocumentId with fn to_json(self) {
  Json::string(self.0)
}

///|
pub impl @json.FromJson for DocumentId with fn from_json(json, path) {
  match json {
    Json::String(s) =>
      DocumentId::parse(s) catch {
        _ => raise @json.JsonDecodeError((path, "invalid document id"))
      }
    _ => raise @json.JsonDecodeError((path, "expected string for DocumentId"))
  }
}

///|
#derive(Eq, Hash, Debug)
pub struct AccountId(String)

///|
pub fn AccountId::parse(value : String) -> AccountId raise InvalidValue {
  guard !value.is_empty() else { raise InvalidAccountId }
  AccountId(value)
}

///|
pub fn AccountId::value(self : Self) -> String {
  self.0
}

///|
pub impl Compare for AccountId with fn compare(self, other) {
  self.0.compare(other.0)
}

///|
pub impl @json.ToJson for AccountId with fn to_json(self) {
  Json::string(self.0)
}

///|
pub impl @json.FromJson for AccountId with fn from_json(json, path) {
  match json {
    Json::String(s) =>
      AccountId::parse(s) catch {
        _ => raise @json.JsonDecodeError((path, "invalid account id"))
      }
    _ => raise @json.JsonDecodeError((path, "expected string for AccountId"))
  }
}

///|
#derive(Eq, Hash, Debug)
pub struct OperationId(String)

///|
pub fn OperationId::parse(value : String) -> OperationId raise InvalidValue {
  guard valid_uuid(value) else { raise InvalidOperationId }
  OperationId(value.to_lower())
}

///|
pub fn OperationId::value(self : Self) -> String {
  self.0
}

///|
pub impl @json.ToJson for OperationId with fn to_json(self) {
  Json::string(self.0)
}

///|
pub impl @json.FromJson for OperationId with fn from_json(json, path) {
  match json {
    Json::String(s) =>
      OperationId::parse(s) catch {
        _ => raise @json.JsonDecodeError((path, "invalid operation id"))
      }
    _ => raise @json.JsonDecodeError((path, "expected string for OperationId"))
  }
}

///|
#derive(Eq, Compare, Debug)
pub struct ChangeTime(Double)

///|
pub fn ChangeTime::parse(value : Double) -> ChangeTime raise InvalidValue {
  guard value >= 0.0 &&
    value <= 9007199254740991.0 &&
    @double.floor(value) == value else {
    raise InvalidChangeTime
  }
  ChangeTime(value)
}

///|
pub fn ChangeTime::value(self : Self) -> Double {
  self.0
}

///|
pub impl @json.ToJson for ChangeTime with fn to_json(self) {
  Json::number(self.0)
}

///|
pub impl @json.FromJson for ChangeTime with fn from_json(json, path) {
  match json {
    Json::Number(n, ..) =>
      ChangeTime::parse(n) catch {
        _ => raise @json.JsonDecodeError((path, "invalid change time"))
      }
    _ => raise @json.JsonDecodeError((path, "expected number for ChangeTime"))
  }
}

///|
#derive(Eq, Compare, Debug)
pub struct SavedRevision(Double)

///|
pub fn SavedRevision::parse(value : Double) -> SavedRevision raise InvalidValue {
  guard value >= 1.0 &&
    value <= 9007199254740991.0 &&
    @double.floor(value) == value else {
    raise InvalidRevision
  }
  SavedRevision(value)
}

///|
pub fn SavedRevision::value(self : Self) -> Double {
  self.0
}

///|
pub impl @json.ToJson for SavedRevision with fn to_json(self) {
  Json::number(self.0)
}

///|
pub impl @json.FromJson for SavedRevision with fn from_json(json, path) {
  match json {
    Json::Number(n, ..) =>
      SavedRevision::parse(n) catch {
        _ => raise @json.JsonDecodeError((path, "invalid saved revision"))
      }
    _ =>
      raise @json.JsonDecodeError((path, "expected number for SavedRevision"))
  }
}

///|
/// Where a document's file is, relative to the synced folder. Because the CLI
/// writes files at paths a server sent, a value of this type never leads out of
/// that folder.
#derive(Debug)
pub struct DocumentPath(String)

///|
/// Names separated by `/`, the last one ending in `.md`. A name does not start
/// with a dot, which excludes `..` as well as hidden files. A Recovery belongs to
/// one device, so its name is no path either.
pub fn DocumentPath::parse(value : String) -> DocumentPath raise InvalidValue {
  guard @utf8.encode(value).length() <= 1024 &&
    value.has_suffix(".md") &&
    !is_recovery(value) &&
    value.split("/").all(is_visible_name) else {
    raise InvalidDocumentPath
  }
  DocumentPath(value)
}

///|
/// Whether a file has the name of a Recovery, which keeps the text of a device
/// beside the one from the cloud.
pub fn is_recovery(path : String) -> Bool {
  path =~ re"(?i:\.recovery(-[0-9]+)?\.md)$"
}

///|
fn is_visible_name(name : StringView) -> Bool {
  !name.is_empty() &&
  !name.has_prefix(".") &&
  @utf8.encode(name).length() <= 255 &&
  name.iter().all(char => !char.is_control() && char != '\\')
}

///|
pub fn DocumentPath::value(self : Self) -> String {
  self.0
}

///|
/// Paths that differ only in the case of ASCII letters are the same place, as
/// they are on a disk that ignores case and in the server's index.
pub impl Eq for DocumentPath with fn equal(self, other) {
  self.0.equal_ignore_ascii_case(other.0)
}

///|
pub impl @json.ToJson for DocumentPath with fn to_json(self) {
  Json::string(self.0)
}

///|
pub impl @json.FromJson for DocumentPath with fn from_json(json, path) {
  match json {
    Json::String(s) =>
      DocumentPath::parse(s) catch {
        _ => raise @json.JsonDecodeError((path, "invalid document path"))
      }
    _ => raise @json.JsonDecodeError((path, "expected string for DocumentPath"))
  }
}
