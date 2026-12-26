///| Pure DOM patch data and O(N) Set-backed incremental reconciliation.

///|
#non_exhaustive
#derive(Debug, Eq)
pub enum DomPatch {
  MakeElement(
    parent_id~ : Int32,
    node_id~ : Int32,
    tag~ : String,
    attrs~ : ReadOnlyArray[@jsx.JsxAttr],
    index~ : Int32,
  )
  MakeText(parent_id~ : Int32, node_id~ : Int32, text~ : String, index~ : Int32)
  MakeExprSpan(
    parent_id~ : Int32,
    node_id~ : Int32,
    raw~ : String,
    index~ : Int32,
  )
  SetText(node_id~ : Int32, text~ : String)
  SetExpr(node_id~ : Int32, raw~ : String)
  SetAttrs(node_id~ : Int32, attrs~ : ReadOnlyArray[@jsx.JsxAttr])
  Release(node_id~ : Int32)
}

///|
/// Walk a frozen `VerifiedNode`, compare against previously-known NodeIds in
/// O(1) via `Set`, and produce patches. Returns `(patches, mounted_ids)` for
/// the next reconcile call. The returned IDs correspond only to nodes with DOM
/// patches; root, fragment, empty-tag recovery, and error projection nodes are
/// not mounted.
fn reconcile_verified(
  root : VerifiedNode,
  existing : ArrayView[Int32],
) -> (Array[DomPatch], Array[Int32]) {
  let existing_set : Set[Int32] = Set::from_iter(existing.iter())
  let reached_set : Set[Int32] = Set([])
  let patches : Array[DomPatch] = []
  let reached : Array[Int32] = []
  walk_verified(root, -1, 0, existing_set, reached_set, patches, reached)
  for id in existing {
    if !reached_set.contains(id) {
      patches.push(DomPatch::Release(node_id=id))
    }
  }
  (patches, reached)
}

///|
fn walk_verified(
  node : VerifiedNode,
  parent_id : Int32,
  idx : Int32,
  existing_set : Set[Int32],
  reached_set : Set[Int32],
  patches : Array[DomPatch],
  reached : Array[Int32],
) -> Unit {
  match node.kind {
    @jsx.JsxNode::Root(..)
    | @jsx.JsxNode::Fragment(..)
    | @jsx.JsxNode::Element(tag="", ..) =>
      for i in 0..<node.children.length() {
        walk_verified(
          node.children[i],
          parent_id,
          i,
          existing_set,
          reached_set,
          patches,
          reached,
        )
      }
    @jsx.JsxNode::Text(s) => {
      let id = node.node_id
      reached.push(id)
      reached_set.insert(id)
      if !existing_set.contains(id) {
        patches.push(
          DomPatch::MakeText(parent_id~, node_id=id, text=s, index=idx),
        )
      } else {
        patches.push(DomPatch::SetText(node_id=id, text=s))
      }
    }
    @jsx.JsxNode::ExprSpan(raw~) => {
      let id = node.node_id
      reached.push(id)
      reached_set.insert(id)
      if !existing_set.contains(id) {
        patches.push(
          DomPatch::MakeExprSpan(parent_id~, node_id=id, raw~, index=idx),
        )
      } else {
        patches.push(DomPatch::SetExpr(node_id=id, raw~))
      }
    }
    @jsx.JsxNode::Element(tag~, attrs~, ..) => {
      let id = node.node_id
      reached.push(id)
      reached_set.insert(id)
      if !existing_set.contains(id) {
        patches.push(
          DomPatch::MakeElement(parent_id~, node_id=id, tag~, attrs~, index=idx),
        )
      } else {
        patches.push(DomPatch::SetAttrs(node_id=id, attrs~))
      }
      for i in 0..<node.children.length() {
        walk_verified(
          node.children[i],
          id,
          i,
          existing_set,
          reached_set,
          patches,
          reached,
        )
      }
    }
    @jsx.JsxNode::Error(_) => ()
  }
}
