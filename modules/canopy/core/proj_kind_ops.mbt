///|
/// What the generic projection layer needs to know about a node payload `T`.
///
/// Each language supplies one value for its payload type and passes it to
/// reconciliation, presentation and editor capabilities. Core stays free of
/// grammar imports: the operations travel as data instead of trait
/// implementations, which a language could not add to a grammar-owned type.
pub struct ProjKindOps[T] {
  /// Whether two payloads are the same kind of node, so the newer one may keep
  /// the older one's identity.
  same_kind : (T, T) -> Bool
  /// Short, stable variant name used in traces, debug output and CSS classes.
  kind_tag : (T) -> String
  /// Human-readable one-line label for tree views.
  label : (T) -> String
  /// Source text inserted when a node of this kind is created empty.
  placeholder : (T) -> String
  /// Source text for the payload.
  unparse : (T) -> String
  /// Whether the payload stands in for missing or malformed source. Without
  /// source text, such a node is a gap to fill; any other node is complete.
  is_error : (T) -> Bool
}

///|
pub fn[T] ProjKindOps::ProjKindOps(
  same_kind~ : (T, T) -> Bool,
  kind_tag~ : (T) -> String,
  label~ : (T) -> String,
  placeholder~ : (T) -> String,
  unparse~ : (T) -> String,
  is_error~ : (T) -> Bool,
) -> ProjKindOps[T] {
  { same_kind, kind_tag, label, placeholder, unparse, is_error, }
}
