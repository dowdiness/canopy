// Kind operations for @json.JsonValue, ported from Loom 277544f
// examples/json/proj_traits.mbt and proj_traits_canonical.mbt.

///|
fn json_same_kind(left : @json.JsonValue, right : @json.JsonValue) -> Bool {
  match (left, right) {
    (Null, Null) => true
    (Bool(_), Bool(_)) => true
    (Number(_), Number(_)) => true
    (String(_), String(_)) => true
    (Array(_), Array(_)) => true
    (Object(_), Object(_)) => true
    (Error(_), Error(_)) => true
    _ => false
  }
}

///|
fn json_kind_tag(value : @json.JsonValue) -> String {
  match value {
    Null => "Null"
    Bool(_) => "Bool"
    Number(_) => "Number"
    String(_) => "String"
    Array(_) => "Array"
    Object(_) => "Object"
    Error(_) => "Error"
  }
}

///|
fn json_format_number(n : Double) -> String {
  let s = n.to_string()
  if s.has_suffix(".0") {
    s[0:s.length() - 2].to_owned()
  } else {
    s
  }
}

///|
fn json_label(value : @json.JsonValue) -> String {
  match value {
    Null => "null"
    Bool(b) => b.to_string()
    Number(n) => json_format_number(n)
    String(s) =>
      if s.length() > 20 {
        "\"" + s[0:20].to_owned() + "...\""
      } else {
        "\"" + s + "\""
      }
    Array(items) => "[" + items.length().to_string() + " items]"
    Object(members) =>
      "{" + members.iter().map(m => m.0).collect().join(", ") + "}"
    Error(msg) => "Error: " + msg
  }
}

///|
fn json_placeholder(value : @json.JsonValue) -> String {
  match value {
    Null => "null"
    Bool(_) => "false"
    Number(_) => "0"
    String(_) => "\"\""
    Array(_) => "[]"
    Object(_) => "{}"
    // Deliberate carve-out: mask error nodes as "null" rather than surfacing
    // `<error: ?>` in the output stream (matches `unparse`).
    Error(_) => "null"
  }
}

///|
fn json_escape_string(s : String) -> String {
  let buf = StringBuilder()
  for ch in s {
    match ch {
      '"' => buf.write_string("\\\"")
      '\\' => buf.write_string("\\\\")
      '\n' => buf.write_string("\\n")
      '\t' => buf.write_string("\\t")
      '\r' => buf.write_string("\\r")
      _ => buf.write_char(ch)
    }
  }
  buf.to_string()
}

///|
fn json_unparse(value : @json.JsonValue, depth : Int32) -> String {
  match value {
    Null => "null"
    Bool(b) => b.to_string()
    Number(n) => json_format_number(n)
    String(s) => "\"" + json_escape_string(s) + "\""
    Array(items) =>
      if items.is_empty() {
        "[]"
      } else {
        let indent = "  ".repeat(depth + 1)
        let close_indent = "  ".repeat(depth)
        let parts = items
          .iter()
          .map(item => indent + json_unparse(item, depth + 1))
          .collect()
        "[\n" + parts.join(",\n") + "\n" + close_indent + "]"
      }
    Object(members) =>
      if members.is_empty() {
        "{}"
      } else {
        let indent = "  ".repeat(depth + 1)
        let close_indent = "  ".repeat(depth)
        let parts = members
          .iter()
          .map(m => {
            indent +
            "\"" +
            json_escape_string(m.0) +
            "\": " +
            json_unparse(m.1, depth + 1)
          })
          .collect()
        "{\n" + parts.join(",\n") + "\n" + close_indent + "}"
      }
    Error(_) => "null"
  }
}

///|
/// How generic projection code reads, labels, and renders `JsonValue` nodes.
pub let json_ops : @core.ProjKindOps[@json.JsonValue] = @core.ProjKindOps(
  same_kind=json_same_kind,
  kind_tag=json_kind_tag,
  label=json_label,
  placeholder=json_placeholder,
  unparse=value => json_unparse(value, 0),
  is_error=value => value is Error(_),
)
