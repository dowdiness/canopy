///| Default-deny Policy (ReadOnlyArray + ToJson), O(1) CompiledPolicy,
/// single-pass checker, zero-copy lexmatch URL inspection, and syntax modes
/// (Strict, Delta, Streaming).

///|
let default_allowed_tags : ReadOnlyArray[String] = [
  "a", "article", "aside", "b", "blockquote", "br", "button", "code", "dd", "div",
  "dl", "dt", "em", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4",
  "h5", "h6", "header", "hr", "i", "img", "input", "label", "li", "main", "nav",
  "ol", "option", "p", "pre", "section", "select", "small", "span", "strong", "sub",
  "sup", "table", "tbody", "td", "textarea", "tfoot", "th", "thead", "tr", "u", "ul",
]

///|
let default_allowed_attrs : ReadOnlyArray[String] = [
  "alt", "aria-describedby", "aria-hidden", "aria-label", "aria-labelledby", "aria-live",
  "checked", "class", "colspan", "disabled", "for", "height", "hidden", "href", "id",
  "max", "min", "name", "placeholder", "readonly", "rel", "role", "rowspan", "selected",
  "src", "step", "tabindex", "target", "title", "type", "value", "width",
]

///|
let default_url_attrs : ReadOnlyArray[String] = [
  "href", "src", "action", "xlink:href", "poster",
]

///|
let default_allowed_url_schemes : ReadOnlyArray[String] = [
  "http", "https", "mailto", "tel",
]

///|
/// Wire-friendly closed-world allowlist policy for untrusted / AI-generated JSX.
///
/// Invariants enforced unconditionally (not configurable):
/// - Inline event handlers (`on*`) are always forbidden.
/// - Renderer identity attribute (`data-node-id`) is always reserved.
/// - Tags and attributes not permitted by the allowlist are always rejected.
#derive(Eq, Debug)
pub struct Policy {
  allowed_tags : ReadOnlyArray[String]
  allowed_attrs : ReadOnlyArray[String]
  url_attrs : ReadOnlyArray[String]
  allowed_url_schemes : ReadOnlyArray[String]
  allow_relative_urls : Bool
  allow_protocol_relative_urls : Bool
  allow_data_attrs : Bool
  allow_expr_attrs : Bool
  allow_expr_children : Bool
}

///|
/// Construct a closed-world HTML policy (defaults to default-deny for untrusted JSX).
pub fn Policy::Policy(
  allowed_tags~ : ReadOnlyArray[String] = default_allowed_tags,
  allowed_attrs~ : ReadOnlyArray[String] = default_allowed_attrs,
  url_attrs~ : ReadOnlyArray[String] = default_url_attrs,
  allowed_url_schemes~ : ReadOnlyArray[String] = default_allowed_url_schemes,
  allow_relative_urls~ : Bool = true,
  allow_protocol_relative_urls~ : Bool = false,
  allow_data_attrs~ : Bool = true,
  allow_expr_attrs~ : Bool = false,
  allow_expr_children~ : Bool = false,
) -> Policy {
  {
    allowed_tags,
    allowed_attrs,
    url_attrs,
    allowed_url_schemes,
    allow_relative_urls,
    allow_protocol_relative_urls,
    allow_data_attrs,
    allow_expr_attrs,
    allow_expr_children,
  }
}

///|
pub impl ToJson for Policy with fn to_json(self) {
  {
    "allowedTags": self.allowed_tags,
    "allowedAttrs": self.allowed_attrs,
    "urlAttrs": self.url_attrs,
    "allowedUrlSchemes": self.allowed_url_schemes,
    "allowRelativeUrls": self.allow_relative_urls,
    "allowProtocolRelativeUrls": self.allow_protocol_relative_urls,
    "allowDataAttrs": self.allow_data_attrs,
    "allowExprAttrs": self.allow_expr_attrs,
    "allowExprChildren": self.allow_expr_children,
  }
}

///|
pub extend Policy with ToJson::{to_json}

// ── String / URL Normalization Helpers ──────────────────────────────────

///|
fn ascii_lowercase(s : String) -> String {
  let sb = StringBuilder()
  for ch in s.iter() {
    let c = ch.to_int()
    if c >= 65 && c <= 90 {
      sb.write_char(Int32::unsafe_to_char(c + 32))
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
/// Strip ASCII whitespace and control characters (`<= 0x20` or `0x7F`) so
/// obfuscated schemes like `"  \tJaVaScRiPt:alert(1)"` or `"java\nscript:"`
/// cannot smuggle past scheme inspection.
fn strip_ascii_controls_and_ws(s : String) -> String {
  let sb = StringBuilder()
  for ch in s.iter() {
    let c = ch.to_int()
    if c > 32 && c != 127 {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn is_event_handler_attr(lower_name : String) -> Bool {
  lower_name.length() > 2 && lower_name.has_prefix("on")
}

///|
fn is_data_attr(lower_name : String) -> Bool {
  lower_name.length() > 5 && lower_name.has_prefix("data-")
}

///|
/// Extract a lowercase scheme prefix before the first `:`, stopping early on
/// `/`, `?`, or `#` (which indicate a relative path/query/fragment), using
/// zero-allocation `lexmatch` over `StringView`.
fn extract_url_scheme(normalized : StringView) -> StringView? {
  lexmatch normalized {
    (re"^[^:/?#]+" as scheme, after=rest) =>
      if rest.has_prefix(":") {
        Some(scheme)
      } else {
        None
      }
    _ => None
  }
}

///|
fn to_lowercase_set(items : ReadOnlyArray[String]) -> Set[String] {
  let set : Set[String] = Set([])
  for item in items {
    set.insert(ascii_lowercase(item))
  }
  set
}

// ── CompiledPolicy (Abstract, Single Source of Truth) ───────────────────

///|
/// Pre-normalized O(1) lookup representation of `Policy`.
/// Single source of truth for single-pass projection verification.
struct CompiledPolicy {
  allowed_tags : Set[String]
  allowed_attrs : Set[String]
  url_attrs : Set[String]
  allowed_url_schemes : Set[String]
  allow_relative_urls : Bool
  allow_protocol_relative_urls : Bool
  allow_data_attrs : Bool
  allow_expr_attrs : Bool
  allow_expr_children : Bool
}

///|
pub fn CompiledPolicy::CompiledPolicy(
  policy~ : Policy = Policy(),
) -> CompiledPolicy {
  {
    allowed_tags: to_lowercase_set(policy.allowed_tags),
    allowed_attrs: to_lowercase_set(policy.allowed_attrs),
    url_attrs: to_lowercase_set(policy.url_attrs),
    allowed_url_schemes: to_lowercase_set(policy.allowed_url_schemes),
    allow_relative_urls: policy.allow_relative_urls,
    allow_protocol_relative_urls: policy.allow_protocol_relative_urls,
    allow_data_attrs: policy.allow_data_attrs,
    allow_expr_attrs: policy.allow_expr_attrs,
    allow_expr_children: policy.allow_expr_children,
  }
}

///|
priv struct PolicyViolation {
  code : String
  message : String
  hint : String
}

///|
pub fn CompiledPolicy::is_url_allowed(
  self : CompiledPolicy,
  raw : String,
) -> Bool {
  let cleaned = ascii_lowercase(strip_ascii_controls_and_ws(raw))
  let view : StringView = cleaned[:]
  match view {
    "" => self.allow_relative_urls
    [.. "//", ..] => self.allow_protocol_relative_urls
    _ =>
      match extract_url_scheme(view) {
        Some(scheme) => self.allowed_url_schemes.contains(scheme.to_owned())
        None => self.allow_relative_urls
      }
  }
}

///|
fn CompiledPolicy::check_tag(
  self : CompiledPolicy,
  tag : String,
) -> PolicyViolation? {
  let lower = ascii_lowercase(tag)
  if !self.allowed_tags.contains(lower) {
    Some({
      code: "JSX_DISALLOWED_TAG",
      message: "Tag <\{tag}> is not in the allowed tag list",
      hint: "Use an allowed HTML tag or add '\{tag}' to Policy.allowed_tags.",
    })
  } else {
    None
  }
}

///|
fn CompiledPolicy::check_attr(
  self : CompiledPolicy,
  tag : String,
  attr : @jsx.JsxAttr,
) -> PolicyViolation? {
  let lower = ascii_lowercase(attr.name)
  if lower == "data-node-id" {
    return Some({
      code: "JSX_RESERVED_ATTR",
      message: "Attribute '\{attr.name}' is reserved for renderer node identity",
      hint: "Remove 'data-node-id'; it is managed internally by the renderer.",
    })
  }
  if is_event_handler_attr(lower) {
    return Some({
      code: "JSX_FORBIDDEN_EVENT_HANDLER",
      message: "Inline event handler attribute '\{attr.name}' is forbidden",
      hint: "Remove '\{attr.name}'; inline event handlers are disallowed.",
    })
  }
  let is_url = self.url_attrs.contains(lower)
  let is_allowed_name = is_url ||
    self.allowed_attrs.contains(lower) ||
    (self.allow_data_attrs && is_data_attr(lower))
  if !is_allowed_name {
    return Some({
      code: "JSX_DISALLOWED_ATTR",
      message: "Attribute '\{attr.name}' is not allowed on <\{tag}>",
      hint: "Remove '\{attr.name}' or add it to Policy.allowed_attrs.",
    })
  }
  if !self.allow_expr_attrs && attr.value is @jsx.JsxAttrValue::ExprSpan(..) {
    return Some({
      code: "JSX_DISALLOWED_EXPR_ATTR",
      message: "Expression attribute '\{attr.name}' is disallowed by policy",
      hint: "Use a string literal or bare boolean attribute.",
    })
  }
  if is_url {
    match attr.value {
      @jsx.JsxAttrValue::StringLit(val) =>
        if !self.is_url_allowed(val) {
          return Some({
            code: "JSX_UNSAFE_URL",
            message: "Unsafe URL value in attribute '\{attr.name}'",
            hint: "Use an allowed URL scheme (e.g. https://, http://, mailto:, or a relative path).",
          })
        }
      @jsx.JsxAttrValue::ExprSpan(raw~) =>
        if !self.is_url_allowed(raw) {
          return Some({
            code: "JSX_UNSAFE_URL",
            message: "Unsafe URL expression in attribute '\{attr.name}'",
            hint: "Use a static safe URL literal.",
          })
        }
      @jsx.JsxAttrValue::Bare => ()
    }
  }
  None
}

///|
fn CompiledPolicy::check_expr_child(self : CompiledPolicy) -> PolicyViolation? {
  if !self.allow_expr_children {
    Some({
      code: "JSX_DISALLOWED_EXPR_CHILD",
      message: "Expression children are disallowed by policy",
      hint: "Replace expression child with static text or enable allow_expr_children.",
    })
  } else {
    None
  }
}

// ── Single-Pass Checker & Extensible Verifier ───────────────────────

///|
struct CheckContext {
  line_index : @diagnostic.LineIndex
  cst_path : String
}

///|
fn CheckContext::new(source : String) -> CheckContext {
  { line_index: @diagnostic.LineIndex::LineIndex(source), cst_path: "root", }
}

///|
pub fn CheckContext::child(
  self : CheckContext,
  segment : String,
) -> CheckContext {
  { ..self, cst_path: "\{self.cst_path}/\{segment}", }
}

///|
pub fn CheckContext::attr_path(
  self : CheckContext,
  attr_name : String,
) -> String {
  "\{self.cst_path}@\{attr_name}"
}

///|
pub fn CheckContext::emit(
  self : CheckContext,
  out : Array[JsxDiagnostic],
  code~ : String,
  severity~ : DiagnosticSeverity = Error,
  span_start~ : Int32,
  span_end~ : Int32,
  message~ : String,
  path? : String,
  hint~ : String? = None,
) -> Unit {
  let pos = self.line_index.line_col(span_start)
  let resolved_path = match path {
    Some(p) => p
    None => self.cst_path
  }
  out.push({
    code,
    severity,
    line: pos.line + 1,
    column: pos.column + 1,
    span_start,
    span_end,
    message,
    path: resolved_path,
    hint,
  })
}

///|
pub(all) struct Rule {
  name : String
  run : (VerifiedNode, CheckContext, Array[JsxDiagnostic]) -> Unit
}

///|
struct Verifier {
  compiled : CompiledPolicy
  extra_rules : Array[Rule]
}

///|
pub fn Verifier::Verifier(policy~ : Policy = Policy()) -> Verifier {
  { compiled: CompiledPolicy(policy~), extra_rules: [], }
}

///|
pub fn Verifier::with_rule(self : Verifier, rule : Rule) -> Verifier {
  let next = self.extra_rules.copy()
  next.push(rule)
  { ..self, extra_rules: next, }
}

///|
/// Single-pass walk checking all `CompiledPolicy` rules in one traversal over
/// an immutable `VerifiedNode` snapshot.
fn CompiledPolicy::walk_and_check(
  self : CompiledPolicy,
  node : VerifiedNode,
  ctx : CheckContext,
  out : Array[JsxDiagnostic],
) -> Unit {
  match node.kind {
    @jsx.JsxNode::Element(tag~, attrs~, ..) => {
      if self.check_tag(tag) is Some(v) {
        ctx.emit(
          out,
          code=v.code,
          span_start=node.start,
          span_end=node.end,
          message=v.message,
          hint=Some(v.hint),
        )
      }
      for attr in attrs {
        if self.check_attr(tag, attr) is Some(v) {
          ctx.emit(
            out,
            code=v.code,
            span_start=node.start,
            span_end=node.end,
            message=v.message,
            path=ctx.attr_path(attr.name),
            hint=Some(v.hint),
          )
        }
      }
    }
    @jsx.JsxNode::ExprSpan(..) =>
      if self.check_expr_child() is Some(v) {
        ctx.emit(
          out,
          code=v.code,
          span_start=node.start,
          span_end=node.end,
          message=v.message,
          hint=Some(v.hint),
        )
      }
    _ => ()
  }
  let tag_counts : Map[String, Int32] = Map([])
  for child in node.children {
    let seg = match child.kind {
      @jsx.JsxNode::Element(tag~, ..) => {
        let idx = tag_counts.get(tag).unwrap_or(0)
        tag_counts[tag] = idx + 1
        "\{tag}[\{idx}]"
      }
      @jsx.JsxNode::Fragment(..) => "Fragment"
      @jsx.JsxNode::Text(_) => "#text"
      @jsx.JsxNode::ExprSpan(..) => "#expr"
      @jsx.JsxNode::Error(_) => "#error"
      @jsx.JsxNode::Root(..) => "root"
    }
    self.walk_and_check(child, ctx.child(seg), out)
  }
}

///|
fn Verifier::check_frozen(
  self : Verifier,
  root : VerifiedNode,
  source : String,
) -> ReadOnlyArray[JsxDiagnostic] {
  let ctx = CheckContext::new(source)
  let out : Array[JsxDiagnostic] = []
  self.compiled.walk_and_check(root, ctx, out)
  for pass in self.extra_rules {
    (pass.run)(root, ctx, out)
  }
  ReadOnlyArray::from_array(out)
}

///|
/// Run the single-pass `CompiledPolicy` check plus any user-registered extra passes.
pub fn Verifier::check(
  self : Verifier,
  root : @core.ProjNode[@jsx.JsxNode],
  source : String,
) -> ReadOnlyArray[JsxDiagnostic] {
  self.check_frozen(freeze_proj_node(root), source)
}

// ── Syntax Verification Mode (Strict / Delta / Streaming) ───────────────

///|
/// Syntax diagnostic handling mode. Policy / security violations are ALWAYS
/// rejected in all three modes:
/// - `Strict`: finalized UI; rejects all syntax errors.
/// - `Delta`: editing an existing document; tolerates pre-existing syntax
///   errors and rejects newly introduced syntax errors.
/// - `Streaming`: incrementally generated UI; tolerates recoverable syntax
///   errors across prefix extensions.
#derive(Eq, Debug)
pub(all) enum VerificationMode {
  Strict
  Delta
  Streaming
}

///|
#valtype
#derive(Eq, Hash)
priv struct DiagKey {
  code : String
  message : String
  span_start : Int32
  span_end : Int32
}

///|
/// Return diagnostics in `after_diags` that were NOT already present (projected
/// through `change_set`) in `before_diags`.
fn find_new_diagnostics(
  before_diags : ReadOnlyArray[JsxDiagnostic],
  after_diags : Array[JsxDiagnostic],
  change_set : @text_change.ChangeSet,
) -> Array[JsxDiagnostic] {
  let projected : Map[DiagKey, Int32] = Map([])
  for d in before_diags {
    let start = d.span_start.to_int()
    let end = d.span_end.to_int()
    let overlaps = change_set.overlaps(start, end) catch { _ => true }
    if overlaps {
      continue
    }
    let (new_start, new_end) = change_set.project_range(start, end) catch {
      _ => continue
    }
    let key : DiagKey = {
      code: d.code,
      message: d.message,
      span_start: new_start.to_int(),
      span_end: new_end.to_int(),
    }
    projected[key] = projected.get(key).unwrap_or(0) + 1
  }
  let newly_introduced : Array[JsxDiagnostic] = []
  for d in after_diags {
    let key : DiagKey = {
      code: d.code,
      message: d.message,
      span_start: d.span_start,
      span_end: d.span_end,
    }
    match projected.get(key) {
      Some(c) if c > 0 => projected[key] = c - 1
      _ => newly_introduced.push(d)
    }
  }
  newly_introduced
}
