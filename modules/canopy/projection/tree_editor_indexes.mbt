// Interactive Tree Editor: Direct O(subtree) and preorder tree queries

///|
/// Append all loaded node IDs in `node`'s subtree in preorder.
fn[T] collect_subtree_ids_from_node(
  node : InteractiveTreeNode[T],
  acc : Array[NodeId],
) -> Unit {
  acc.push(node.id)
  match node.children {
    Loaded(children) =>
      for child in children {
        collect_subtree_ids_from_node(child, acc)
      }
    Elided(_) => ()
  }
}

///|
/// Collect all loaded node IDs in the subtree rooted at `root_id`.
fn[T] collect_subtree_ids(
  state : TreeEditorState[T],
  root_id : NodeId,
) -> Array[NodeId] {
  let acc : Array[NodeId] = []
  if state.loaded_nodes.get(root_id) is Some(node) {
    collect_subtree_ids_from_node(node, acc)
  }
  acc
}

///|
/// Return whether `target` appears anywhere in `node`'s loaded subtree.
fn[T] contains_node_id(node : InteractiveTreeNode[T], target : NodeId) -> Bool {
  if node.id == target {
    return true
  }
  match node.children {
    Loaded(children) =>
      for child in children {
        if contains_node_id(child, target) {
          return true
        }
      }
    Elided(_) => ()
  }
  false
}

///|
/// Check whether `node_id` is a strict descendant of `ancestor_id` in the
/// loaded interactive tree.
fn[T] is_descendant_of(
  state : TreeEditorState[T],
  node_id : NodeId,
  ancestor_id : NodeId,
) -> Bool {
  if node_id == ancestor_id || state.loaded_nodes.get(node_id) is None {
    return false
  }
  match state.loaded_nodes.get(ancestor_id) {
    Some(ancestor) => contains_node_id(ancestor, node_id)
    None => false
  }
}

///|
/// Collect all loaded node IDs between `start` and `end` (inclusive) in preorder.
fn[T] collect_nodes_in_range(
  state : TreeEditorState[T],
  start : NodeId,
  end : NodeId,
) -> Array[NodeId] {
  let ids : Array[NodeId] = []
  if state.tree is Some(root) {
    collect_subtree_ids_from_node(root, ids)
  }
  let mut start_idx : Int32? = None
  let mut end_idx : Int32? = None
  for i, id in ids {
    if id == start {
      start_idx = Some(i)
    }
    if id == end {
      end_idx = Some(i)
    }
  }
  match (start_idx, end_idx) {
    (Some(a), Some(b)) => {
      let lo = if a < b { a } else { b }
      let hi = if a > b { a } else { b }
      [
        for i in lo..<=hi => ids[i]
      ]
    }
    _ => []
  }
}
