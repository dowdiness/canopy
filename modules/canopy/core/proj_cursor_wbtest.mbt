// Whitebox tests for ProjNode tree navigation (proj_cursor.mbt).

///|
fn make_node(id : Int32, children : Array[ProjNode[Int32]]) -> ProjNode[Int32] {
  ProjNode(id, 0, 0, id, children)
}

// Test tree:
//       0
//      / \
//     1   2
//    /|   |
//   3 4   5

///|
fn test_tree() -> ProjNode[Int32] {
  make_node(0, [
    make_node(1, [make_node(3, []), make_node(4, [])]),
    make_node(2, [make_node(5, [])]),
  ])
}

///|
fn step_id(id : NodeId, dir : Direction, tree : ProjNode[Int32]) -> NodeId? {
  ProjCursor::at(id).step(dir, tree).map(ProjCursor::id)
}

///|
test "find_path_to: root, children, grandchild, missing" {
  let tree = test_tree()
  @debug.debug_inspect(
    find_path_to(tree, NodeId(0)),
    content=(
      #|Some([])
    ),
  )
  @debug.debug_inspect(
    find_path_to(tree, NodeId(1)),
    content=(
      #|Some([0])
    ),
  )
  @debug.debug_inspect(
    find_path_to(tree, NodeId(2)),
    content=(
      #|Some([1])
    ),
  )
  @debug.debug_inspect(
    find_path_to(tree, NodeId(4)),
    content=(
      #|Some([0, 1])
    ),
  )
  inspect(find_path_to(tree, NodeId(99)) is None, content="true")
}

///|
test "ProjCursor::step Up" {
  let tree = test_tree()
  inspect(step_id(NodeId(0), Up, tree) is None, content="true")
  @debug.debug_inspect(step_id(NodeId(1), Up, tree), content="Some(NodeId(0))")
  @debug.debug_inspect(step_id(NodeId(4), Up, tree), content="Some(NodeId(1))")
  @debug.debug_inspect(step_id(NodeId(5), Up, tree), content="Some(NodeId(2))")
}

///|
test "ProjCursor::step Down" {
  let tree = test_tree()
  @debug.debug_inspect(
    step_id(NodeId(0), Down, tree),
    content="Some(NodeId(1))",
  )
  @debug.debug_inspect(
    step_id(NodeId(2), Down, tree),
    content="Some(NodeId(5))",
  )
  inspect(step_id(NodeId(3), Down, tree) is None, content="true")
  inspect(step_id(NodeId(5), Down, tree) is None, content="true")
}

///|
test "ProjCursor::step Left and Right" {
  let tree = test_tree()
  inspect(step_id(NodeId(1), Left, tree) is None, content="true")
  @debug.debug_inspect(
    step_id(NodeId(2), Left, tree),
    content="Some(NodeId(1))",
  )
  @debug.debug_inspect(
    step_id(NodeId(4), Left, tree),
    content="Some(NodeId(3))",
  )
  inspect(step_id(NodeId(0), Left, tree) is None, content="true")
  @debug.debug_inspect(
    step_id(NodeId(1), Right, tree),
    content="Some(NodeId(2))",
  )
  inspect(step_id(NodeId(2), Right, tree) is None, content="true")
  @debug.debug_inspect(
    step_id(NodeId(3), Right, tree),
    content="Some(NodeId(4))",
  )
  inspect(step_id(NodeId(0), Right, tree) is None, content="true")
}

///|
test "ProjCursor::step recovers transparently from stale cached path" {
  let tree1 = test_tree()
  // Start at node 4 (path [0, 1])
  let c4 = ProjCursor::at(NodeId(0))
    .step(Down, tree1)
    .bind(c => c.step(Down, tree1))
    .bind(c => c.step(Right, tree1))
    .unwrap()
  @debug.assert_eq(c4.id(), NodeId(4))
  // Reorder tree so node 4 moved to [1, 0] with sibling node 6 at [1, 1]
  let tree2 = make_node(0, [
    make_node(1, []),
    make_node(2, [make_node(4, []), make_node(6, [])]),
  ])
  // Stale cursor still moves Right to node 6 on the first step
  let c6 = c4.step(Right, tree2)
  @debug.debug_inspect(c6.map(ProjCursor::id), content="Some(NodeId(6))")
}

///|
test "ProjCursor::step missing cursor and single-node tree" {
  let tree = test_tree()
  inspect(step_id(NodeId(99), Down, tree) is None, content="true")
  let single = make_node(0, [])
  inspect(step_id(NodeId(0), Up, single) is None, content="true")
  inspect(step_id(NodeId(0), Down, single) is None, content="true")
  inspect(step_id(NodeId(0), Left, single) is None, content="true")
  inspect(step_id(NodeId(0), Right, single) is None, content="true")
}

///|
test "ProjCursor::equal ignores internal cached path" {
  let root = test_tree()
  let stepped = ProjCursor::at(root.id()).step(Down, root).unwrap()
  let fresh = ProjCursor::at(stepped.id())
  inspect(stepped == fresh, content="true")
}

///|
test "ProjCursor: Hash agrees with logical Eq ignoring cached path" {
  let root = test_tree()
  let from_root = ProjCursor::at(NodeId::from_int(0))
    .step(Down, root)
    .unwrap()
    .step(Down, root)
    .unwrap()
  let fresh = ProjCursor::at(NodeId::from_int(3))
  assert_eq(from_root, fresh)
  assert_eq(from_root.hash(), fresh.hash())
  let set : Set[ProjCursor] = Set([from_root])
  assert_true(set.contains(fresh))
}

///|
test "SourceMap: index alias returns Range matching Map::at semantics" {
  let root = test_tree()
  let sm = SourceMap::from_ast(root)
  let id = NodeId::from_int(3)
  assert_eq(Some(sm[id]), sm.get_range(id))
  assert_eq(sm.at(id), sm[id])
}

///|
test "SourceMap: lazy ranges index and logical Eq ignore derived cache" {
  let root = ProjNode(0, 0, 10, 0, [ProjNode(1, 0, 4, 1, [])])
  let sm1 = SourceMap::from_ast(root)
  let sm2 = SourceMap::new()
  sm2.patch_subtree(root)
  // Both are logically equal before or after position queries populate `ranges`
  assert_eq(sm1, sm2)
  assert_eq(sm2.innermost_node_at(2), Some(NodeId::from_int(1)))
  assert_eq(sm1, sm2)
}
