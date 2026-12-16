// ProjNode tree navigation via a self-healing cursor.
//
// `ProjCursor` pairs a `NodeId` with a cached root-to-node child-index path.
// On `step`, the cached path is validated in O(depth); if stale (e.g. after a
// projection reconcile), it is transparently re-resolved via DFS so callers
// never have to retry or manage a separate `Array[Int32]?` cache.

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
  path : ReadOnlyArray[Int32]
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
/// DFS walk — find the sequence of child indices from root to target NodeId.
/// Returns None when the target is not in the tree.
fn[T] find_path_to(
  root : ProjNode[T],
  target : NodeId,
) -> ReadOnlyArray[Int32]? {
  let acc : Array[Int32] = []
  fn go(node : ProjNode[T]) -> Bool {
    if node.id() == target {
      return true
    }
    for i, child in node.children {
      acc.push(i)
      if go(child) {
        return true
      }
      let _ = acc.pop()
    }
    false
  }
  if go(root) {
    Some(ReadOnlyArray::from_array(acc))
  } else {
    None
  }
}

///|
/// Walk `root` following `path`, returning the node at that depth.
fn[T] walk_path(root : ProjNode[T], path : ArrayView[Int32]) -> ProjNode[T]? {
  for idx in path; node = root {
    guard node.children.get(idx) is Some(child) else { break None }
    continue child
  } nobreak {
    Some(node)
  }
}

///|
fn[T] ProjCursor::resolve_path(
  self : ProjCursor,
  root : ProjNode[T],
) -> ReadOnlyArray[Int32]? {
  match walk_path(root, self.path) {
    Some(node) if node.id() == self.id => Some(self.path)
    _ => find_path_to(root, self.id)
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
  guard self.resolve_path(root) is Some(path) else { return None }
  match (direction, path[:]) {
    (Up, [.. parent_path, _]) =>
      match walk_path(root, parent_path) {
        Some(parent) =>
          Some({
            id: parent.id(),
            path: ReadOnlyArray::from_array(parent_path.to_owned()),
          })
        None => None
      }
    (Down, _) =>
      match walk_path(root, path) {
        Some({ children: [first, ..], .. }) =>
          Some({ id: first.id(), path: ReadOnlyArray::from_array([..path, 0]), })
        _ => None
      }
    (Left, [.. parent_path, idx]) if idx > 0 =>
      match walk_path(root, parent_path) {
        Some(parent) if parent.children.get(idx - 1) is Some(sib) =>
          Some({
            id: sib.id(),
            path: ReadOnlyArray::from_array([..parent_path, idx - 1]),
          })
        _ => None
      }
    (Right, [.. parent_path, idx]) =>
      match walk_path(root, parent_path) {
        Some(parent) if parent.children.get(idx + 1) is Some(sib) =>
          Some({
            id: sib.id(),
            path: ReadOnlyArray::from_array([..parent_path, idx + 1]),
          })
        _ => None
      }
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
