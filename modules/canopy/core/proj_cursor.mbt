// ProjNode tree navigation via a self-healing cursor.
//
// `ProjCursor` pairs a `NodeId` with a cached root-to-node child-index path.
// On `step`, the cached path is validated in a single O(depth) walk; if stale
// (e.g. after a projection reconcile), it is transparently re-resolved via DFS
// so callers never have to retry or manage a separate path cache.

///|
#derive(Debug, Eq)
pub(all) enum Direction {
  Up
  Down
  Left
  Right
}

///|
#derive(Debug)
struct ProjCursor {
  id : NodeId
  path : Array[Int32]
}

///|
/// Logical cursor equality compares focused `NodeId` only, ignoring the
/// internal cached path.
pub impl Eq for ProjCursor with fn equal(self, other) {
  self.id == other.id
}

///|
/// Logical cursor hash matches `Eq` by hashing focused `NodeId` only.
pub impl Hash for ProjCursor with fn hash_combine(self, hasher) {
  self.id.hash_combine(hasher)
}

///|
/// Construct a cursor positioned at `id` without a cached path.
pub fn ProjCursor::at(id : NodeId) -> ProjCursor {
  { id, path: [], }
}

///|
/// Return the currently focused `NodeId`.
pub fn ProjCursor::id(self : ProjCursor) -> NodeId {
  self.id
}

///|
/// DFS walk — find the child-index path, node, and parent for `target`.
/// Returns `None` when `target` is not in the tree.
fn[T] find_focus(
  root : ProjNode[T],
  target : NodeId,
) -> (Array[Int32], ProjNode[T], ProjNode[T]?)? {
  let acc : Array[Int32] = []
  fn go(
    node : ProjNode[T],
    parent : ProjNode[T]?,
  ) -> (ProjNode[T], ProjNode[T]?)? {
    if node.id() == target {
      return Some((node, parent))
    }
    for i, child in node.children {
      acc.push(i)
      if go(child, Some(node)) is Some(found) {
        return Some(found)
      }
      let _ = acc.pop()
    }
    None
  }
  go(root, None).map(found => (acc, found.0, found.1))
}

///|
/// Walk `root` following `path`, returning the node at that depth and its parent.
fn[T] walk_path(
  root : ProjNode[T],
  path : ArrayView[Int32],
) -> (ProjNode[T], ProjNode[T]?)? {
  let mut parent : ProjNode[T]? = None
  let mut node = root
  for idx in path {
    guard node.children.get(idx) is Some(child) else { return None }
    parent = Some(node)
    node = child
  }
  Some((node, parent))
}

///|
fn[T] ProjCursor::resolve_focus(
  self : ProjCursor,
  root : ProjNode[T],
) -> (Array[Int32], ProjNode[T], ProjNode[T]?)? {
  match walk_path(root, self.path) {
    Some((node, parent)) if node.id() == self.id =>
      Some((self.path, node, parent))
    _ => find_focus(root, self.id)
  }
}

///|
/// Move one step in `direction` within `root`.
/// Returns `None` only when `self.id` is not in `root` or the move hits a tree
/// boundary (Up from root, Down from leaf, Left from first sibling, Right from
/// last sibling).
pub fn[T] ProjCursor::step(
  self : ProjCursor,
  direction : Direction,
  root : ProjNode[T],
) -> ProjCursor? {
  guard self.resolve_focus(root) is Some((path, node, parent)) else {
    return None
  }
  match (direction, path, parent) {
    (Up, [.. parent_path, _], Some(p)) =>
      Some({ id: p.id(), path: parent_path.to_owned(), })
    (Down, _, _) =>
      match node.children {
        [first, ..] => Some({ id: first.id(), path: [..path, 0], })
        [] => None
      }
    (Left, [.. parent_path, idx], Some(p)) if idx > 0 =>
      p.children
      .get(idx - 1)
      .map(sib => { id: sib.id(), path: [..parent_path, idx - 1], })
    (Right, [.. parent_path, idx], Some(p)) =>
      p.children
      .get(idx + 1)
      .map(sib => { id: sib.id(), path: [..parent_path, idx + 1], })
    _ => None
  }
}

///|
pub extend Direction with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend Direction with Eq::{equal, not_equal}

///|
pub extend ProjCursor with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend ProjCursor with Hash::{hash, hash_combine}
