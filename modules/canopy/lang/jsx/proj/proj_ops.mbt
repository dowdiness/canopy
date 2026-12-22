// Kind operations for @jsx.JsxNode, ported from Loom 277544f
// examples/jsx/proj_traits.mbt.

///|
const LABEL_MAX : Int32 = 30

///|
/// Truncate by scalar characters, not UTF-16 code units — a code-unit
/// slice at the cap can split a surrogate pair (labels are display text).
fn truncate_label(text : String) -> String {
  if text.length() <= LABEL_MAX {
    return text
  }
  let buf = StringBuilder()
  for c in text.iter().take(LABEL_MAX) {
    buf.write_char(c)
  }
  buf.write_string("...")
  buf.to_string()
}

///|
fn jsx_children(node : @jsx.JsxNode) -> ReadOnlyArray[@jsx.JsxNode] {
  match node {
    Root(children~) | Fragment(children~) | Element(children~, ..) => children
    Text(_) | ExprSpan(..) | Error(_) => []
  }
}

///|
fn jsx_same_kind(left : @jsx.JsxNode, right : @jsx.JsxNode) -> Bool {
  match (left, right) {
    (Element(tag=a, ..), Element(tag=b, ..)) => a == b
    (Root(..), Root(..))
    | (Fragment(..), Fragment(..))
    | (Text(_), Text(_))
    | (ExprSpan(..), ExprSpan(..))
    | (Error(_), Error(_)) => true
    _ => false
  }
}

///|
fn jsx_kind_tag(node : @jsx.JsxNode) -> String {
  match node {
    Root(..) => "Root"
    Element(..) => "Element"
    Fragment(..) => "Fragment"
    Text(_) => "Text"
    ExprSpan(..) => "ExprSpan"
    Error(_) => "Error"
  }
}

///|
fn jsx_label(node : @jsx.JsxNode) -> String {
  match node {
    Root(children~) => "[" + children.length().to_string() + " children]"
    Element(tag~, ..) => "<" + tag + ">"
    Fragment(..) => "<>"
    Text(text) => truncate_label(text)
    ExprSpan(raw~) => "{" + truncate_label(raw) + "}"
    Error(message) => truncate_label(message)
  }
}

///|
/// Quote an attribute string so it re-parses to the same content: `"` by
/// default, `'` when the content contains a double quote, and — when both
/// quote kinds appear — `"` with the doubles backslash-escaped.
fn quote_attr_string(content : String) -> String {
  if !content.contains("\"") {
    "\"" + content + "\""
  } else if !content.contains("'") {
    "'" + content + "'"
  } else {
    "\"" + content.replace_all(old="\"", new="\\\"") + "\""
  }
}

///|
fn unparse_attr(attr : @jsx.JsxAttr) -> String {
  match attr.value {
    StringLit(content) => " " + attr.name + "=" + quote_attr_string(content)
    ExprSpan(raw~) => " " + attr.name + "={" + raw + "}"
    Bare => " " + attr.name
  }
}

///|
fn jsx_unparse(node : @jsx.JsxNode) -> String {
  match node {
    Root(children~) => children.iter().map(jsx_unparse).collect().join("")
    Element(tag~, attrs~, children~) => {
      let attr_text = attrs.iter().map(unparse_attr).collect().join("")
      if children.is_empty() {
        "<" + tag + attr_text + "/>"
      } else {
        "<" +
        tag +
        attr_text +
        ">" +
        children.iter().map(jsx_unparse).collect().join("") +
        "</" +
        tag +
        ">"
      }
    }
    Fragment(children~) =>
      "<>" + children.iter().map(jsx_unparse).collect().join("") + "</>"
    Text(text) => text
    ExprSpan(raw~) => "{" + raw + "}"
    Error(text) => text
  }
}

///|
/// How generic projection code reads, labels, and renders `JsxNode` nodes.
pub let jsx_ops : @core.ProjKindOps[@jsx.JsxNode] = @core.ProjKindOps(
  same_kind=jsx_same_kind,
  kind_tag=jsx_kind_tag,
  label=jsx_label,
  placeholder=_ => "...",
  unparse=jsx_unparse,
  // The parser reports an empty document as missing input.
  is_error=node => node is (Error(_) | Root(children=[])),
)
