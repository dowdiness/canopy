// SourceMap: Bidirectional mapping between AST nodes and UTF-16 source ranges.
// Built as a snapshot per projection pass for projectional editing.

///|
using @loomcore {type Range}

///|
/// Maps between AST node IDs and half-open UTF-16 code-unit source ranges.
/// Ranges here are `@loomcore.Range`; do not pass eg-walker item-space ranges
/// or ProseMirror tree positions to SourceMap APIs.
#derive(Debug, Eq)
struct SourceMap {
  /// NodeId → UTF-16 source range mapping
  node_to_range : Map[NodeId, Range]
  /// Token-level UTF-16 source spans within nodes (e.g., param name in lambda,
  /// binding name in let). Outer key = NodeId of containing node, inner key =
  /// token role name, value = Range.
  token_spans : Map[NodeId, Map[String, Range]]
  /// Nodes synthesized by desugaring (no standalone replaceable source range)
  synthetic_nodes : Set[NodeId]
}

///|
/// Create an empty SourceMap
pub fn SourceMap::new() -> SourceMap {
  { node_to_range: Map([]), token_spans: Map([]), synthetic_nodes: Set([]), }
}

///|
/// Build a SourceMap from a ProjNode tree
pub fn[T] SourceMap::from_ast(root : ProjNode[T]) -> SourceMap {
  let map = SourceMap::new()
  root.walk_preorder(n => map.node_to_range[n.id()] = Range::new(n.start, n.end))
  map
}

///|
/// Get the half-open UTF-16 source range for a node, or `None` if unmapped,
/// matching MoonBit standard library `Map::get` semantics.
pub fn SourceMap::get(self : SourceMap, node_id : NodeId) -> Range? {
  self.node_to_range.get(node_id)
}

///|
/// Get the half-open UTF-16 source range for a mapped node (aborts if unmapped),
/// matching MoonBit standard library `Map::at` / `m[k]` semantics.
#alias("_[_]")
pub fn SourceMap::at(self : SourceMap, node_id : NodeId) -> Range {
  self.node_to_range[node_id]
}

///|
/// Find all nodes that contain a given UTF-16 source offset.
/// Returns nodes sorted by containing-range length descending — outermost
/// (largest range) first, innermost (smallest range) last. Agrees with
/// `innermost_node_at`'s `minimum_by_length` semantics: the last element is
/// the innermost node.
///
/// Among nodes of equal range length, relative order is unspecified.
/// Strict containment of consecutive ranges (parent encloses child) further
/// relies on the input being a tree of non-overlapping sibling ranges — the
/// invariant satisfied by `SourceMap::from_ast`.
pub fn SourceMap::nodes_at_position(
  self : SourceMap,
  position : Int32,
) -> Array[NodeId] {
  let pairs : Array[(Range, NodeId)] = []
  for node_id, range in self.node_to_range {
    if range.contains(position) {
      pairs.push((range, node_id))
    }
  }
  // Negated length key sorts descending: outermost (largest range) first.
  pairs.sort_by_key(p => -p.0.length())
  pairs.map(p => p.1)
}

///|
/// Find the innermost (smallest) node containing a UTF-16 source offset.
pub fn SourceMap::innermost_node_at(
  self : SourceMap,
  position : Int32,
) -> NodeId? {
  let mut best : (Range, NodeId)? = None
  for node_id, range in self.node_to_range {
    if range.contains(position) {
      best = match best {
        None => Some((range, node_id))
        Some((best_range, _)) =>
          if best_range.minimum_by_length(range) == best_range {
            best
          } else {
            Some((range, node_id))
          }
      }
    }
  }
  best.map(p => p.1)
}

///|
/// Get the number of mapped nodes
pub fn SourceMap::node_count(self : SourceMap) -> Int32 {
  self.node_to_range.length()
}

///|
/// Set a token-level UTF-16 source span for a specific role within a node.
/// For example, set_token_span(lambda_id, "param", Range::new(2, 3))
/// records that the param name occupies source offsets 2..3.
pub fn SourceMap::set_token_span(
  self : SourceMap,
  node_id : NodeId,
  role : String,
  range : Range,
) -> Unit {
  match self.token_spans.get(node_id) {
    Some(roles) => roles[role] = range
    None => {
      let roles : Map[String, Range] = Map([])
      roles[role] = range
      self.token_spans[node_id] = roles
    }
  }
}

///|
/// Find a token within a syntax node and record its span for a specific role.
pub fn SourceMap::set_span_from_token(
  self : SourceMap,
  node_id : NodeId,
  role : String,
  syntax_node : @seam.SyntaxNode,
  token_kind : @seam.RawKind,
) -> Unit {
  match syntax_node.find_token(token_kind) {
    Some(tok) =>
      self.set_token_span(
        node_id,
        role,
        @loomcore.Range::new(tok.start(), tok.end()),
      )
    None => ()
  }
}

///|
/// Get the token-level span for a specific role within a node.
/// Returns None if no token span is recorded for that node/role.
pub fn SourceMap::get_token_span(
  self : SourceMap,
  node_id : NodeId,
  role : String,
) -> Range? {
  match self.token_spans.get(node_id) {
    Some(roles) => roles.get(role)
    None => None
  }
}

///|
/// Get all token-level spans for a node as (role, range) pairs sorted by
/// range start position. Returns an empty array if no spans are recorded.
pub fn SourceMap::get_all_token_spans(
  self : SourceMap,
  node_id : NodeId,
) -> Array[(String, Range)] {
  match self.token_spans.get(node_id) {
    Some(roles) => {
      let pairs : Array[(String, Range)] = [
        for role, range in roles => (role, range)
      ]
      pairs.sort_by_key(p => p.1.start)
      pairs
    }
    None => []
  }
}

///|
/// Mark a node as synthesized by desugaring (not backed by a standalone
/// replaceable source expression range).
pub fn SourceMap::mark_synthetic(self : SourceMap, node_id : NodeId) -> Unit {
  self.synthetic_nodes.insert(node_id)
}

///|
/// Return whether `node_id` was marked synthetic during span population.
pub fn SourceMap::is_synthetic(self : SourceMap, node_id : NodeId) -> Bool {
  self.synthetic_nodes.contains(node_id)
}

///|
pub impl ToJson for SourceMap with fn to_json(self) {
  let entries : Array[Json] = []
  for node_id, range in self.node_to_range {
    let entry : Map[String, Json] = Map([])
    entry["node_id"] = Json(node_id.0)
    entry["start"] = Json(range.start)
    entry["end"] = Json(range.end)
    // Include token spans if present for this node
    match self.token_spans.get(node_id) {
      Some(roles) => {
        let token_spans_json : Map[String, Json] = Map([])
        for role, span in roles {
          token_spans_json[role] = { "start": span.start, "end": span.end }
        }
        entry["token_spans"] = Json::object(token_spans_json)
      }
      None => ()
    }
    if self.synthetic_nodes.contains(node_id) {
      entry["synthetic"] = Json(true)
    }
    entries.push(Json::object(entry))
  }
  Json::array(entries)
}

///|
pub extend SourceMap with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend SourceMap with Eq::{equal, not_equal}

///|
pub extend SourceMap with ToJson::{to_json}
