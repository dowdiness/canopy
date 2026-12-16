// Property-based tests for source_map.mbt using @qc (quickcheck).
// These test structural invariants: node coverage, range enclosure,
// and position-query ordering/minimality.

///|
/// Property 1: Every node in a ProjNode tree has a range in the SourceMap.
/// SourceMap::from_ast should produce an entry for every node in the tree.
fn prop_from_ast_covers_all_nodes(expr : TestExpr) -> Bool {
  let counter = Ref(0)
  let root = to_proj_node(expr, counter)
  let sm = SourceMap::from_ast(root)
  let ids = collect_ids(root)
  if sm.node_count() != ids.length() {
    return false
  }
  for id in ids {
    if sm.get(NodeId::from_int(id)) is None {
      return false
    }
  }
  true
}

///|
test "property: from_ast covers all nodes" {
  @qc.quick_check_fn(prop_from_ast_covers_all_nodes)
}

///|
/// Convert a TestExpr into a ProjNode with non-trivial, nested ranges.
/// Parent range encloses children: parent=[start, start+total_width).
/// This produces valid nesting so position queries are meaningful.
fn to_proj_node_with_ranges(
  expr : TestExpr,
  counter : Ref[Int32],
  offset : Ref[Int32],
) -> ProjNode[TestExpr] {
  match expr {
    Leaf(s) => {
      let start = offset.val
      let end = start + s.length().max(1)
      offset.val = end
      let id = next_proj_node_id(counter)
      ProjNode(expr, start, end, id, [])
    }
    Branch(_, cs) => {
      let start = offset.val
      let children : Array[ProjNode[TestExpr]] = []
      for c in cs {
        children.push(to_proj_node_with_ranges(c, counter, offset))
      }
      let end = offset.val.max(start + 1)
      offset.val = end
      let id = next_proj_node_id(counter)
      ProjNode(expr, start, end, id, children)
    }
  }
}

///|
/// Property 2: Parent ranges enclose child ranges in the SourceMap.
/// For every node with children, the parent's range should contain
/// each child's range.
fn prop_parent_encloses_children(expr : TestExpr) -> Bool {
  let counter = Ref(0)
  let offset = Ref(0)
  let root = to_proj_node_with_ranges(expr, counter, offset)
  let sm = SourceMap::from_ast(root)
  check_enclosure(root, sm)
}

///|
fn check_enclosure(node : ProjNode[TestExpr], sm : SourceMap) -> Bool {
  let parent_range = match sm.get(node.id()) {
    Some(r) => r
    None => return false
  }
  for child in node.children {
    let child_range = match sm.get(child.id()) {
      Some(r) => r
      None => return false
    }
    if child_range.start < parent_range.start ||
      child_range.end > parent_range.end {
      return false
    }
    if !check_enclosure(child, sm) {
      return false
    }
  }
  true
}

///|
test "property: parent ranges enclose child ranges" {
  @qc.quick_check_fn(prop_parent_encloses_children)
}

///|
/// Property 3: innermost_node_at returns the node with the smallest
/// containing range among all nodes that contain the query position.
/// Probes multiple positions across the root range for better coverage.
fn prop_innermost_node_has_minimal_range(expr : TestExpr) -> Bool {
  let counter = Ref(0)
  let offset = Ref(0)
  let root = to_proj_node_with_ranges(expr, counter, offset)
  let sm = SourceMap::from_ast(root)
  let root_range = match sm.get(root.id()) {
    Some(r) => r
    None => return true
  }
  // Probe at start, midpoint, and end-1 of the root range
  let positions = [
    root_range.start,
    (root_range.start + root_range.end) / 2,
    (root_range.end - 1).max(root_range.start),
  ]
  for pos in positions {
    match sm.innermost_node_at(pos) {
      None => return false // should find at least the root
      Some(nid) => {
        let innermost_range = match sm.get(nid) {
          Some(r) => r
          None => return false
        }
        // Must contain the position
        if !innermost_range.contains(pos) {
          return false
        }
        // Verify minimality: no other node has a strictly smaller
        // containing range
        let innermost_len = innermost_range.end - innermost_range.start
        let all_containing = sm.nodes_at_position(pos)
        for other_nid in all_containing {
          match sm.get(other_nid) {
            Some(other_range) => {
              let other_len = other_range.end - other_range.start
              if other_len < innermost_len {
                return false
              }
            }
            None => ()
          }
        }
      }
    }
  }
  true
}

///|
test "property: innermost_node_at returns minimal containing node" {
  @qc.quick_check_fn(prop_innermost_node_has_minimal_range)
}

///|
/// Property 4: nodes_at_position returns nodes ordered outermost→innermost.
/// For any two consecutive nodes in the returned array, the earlier node's
/// range must contain (or equal) the later node's range — equivalently,
/// `prev.length() >= curr.length()`. The two formulations agree on properly
/// nested AST trees, where any two ranges containing the same point are in
/// a containment relationship.
fn prop_nodes_at_position_outermost_first(expr : TestExpr) -> Bool {
  let counter = Ref(0)
  let offset = Ref(0)
  let root = to_proj_node_with_ranges(expr, counter, offset)
  let sm = SourceMap::from_ast(root)
  guard sm.get(root.id()) is Some(root_range) else { return true }
  let positions = [
    root_range.start,
    (root_range.start + root_range.end) / 2,
    (root_range.end - 1).max(root_range.start),
  ]
  for pos in positions {
    let ids = sm.nodes_at_position(pos)
    for i in 1..<ids.length() {
      guard sm.get(ids[i - 1]) is Some(prev) else { return false }
      guard sm.get(ids[i]) is Some(curr) else { return false }
      if prev.start > curr.start || prev.end < curr.end {
        return false
      }
    }
  }
  true
}

///|
test "property: nodes_at_position returns outermost first" {
  @qc.quick_check_fn(prop_nodes_at_position_outermost_first)
}
