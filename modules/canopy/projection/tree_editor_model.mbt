// Interactive Tree Editor: Data types, rendering model, and editor state

///|
/// Rendered children for an interactive node.
#derive(Debug)
pub enum InteractiveChildren[T] {
  Loaded(Array[InteractiveTreeNode[T]])
  Elided(Int32)
}

///|
/// Interactive tree node with editing state
#derive(Debug)
pub struct InteractiveTreeNode[T] {
  id : NodeId
  kind : T
  label : String
  children : InteractiveChildren[T]
  /// Currently selected
  selected : Bool
  /// Inline editing active
  editing : Bool
  /// Subtree collapsed
  collapsed : Bool
  /// Valid drop zone
  drop_target : Bool
  /// Corresponding text range
  text_range : Range
}

///|
/// Short structural label for inspector + debug traces. Format matches
/// `Show for @core.ProjNode`: `"#<id> <kind_tag> [<range>]"`. Depth-1
/// only — children, editing-state flags, and `text_range` field internals
/// are not recursed. NodeId is destructured directly (not `id.to_string()`)
/// because `Show for NodeId` still emits `"NodeId(N)"`.
/// See docs/plans/2026-05-16-show-unification.md.
pub impl[T : Renderable] Show for InteractiveTreeNode[T] with fn output(
  self,
  logger,
) {
  let NodeId(n) = self.id
  let tag = Renderable::kind_tag(self.kind)
  logger.write_string(
    "#\{n} \{tag} [\{self.text_range.start}..\{self.text_range.end}]",
  )
}

///|
/// Create an interactive tree node from a ProjNode with default (unselected,
/// uncollapsed) UI state.
pub fn[T : Renderable] InteractiveTreeNode::from_term_node(
  node : ProjNode[T],
  source_map : SourceMap,
) -> InteractiveTreeNode[T] {
  let node_id = node.id()
  let text_range = match source_map.get(node_id) {
    Some(range) => range
    None => Range::new(node.start, node.end)
  }
  let children = node.children.map(child => {
    InteractiveTreeNode::from_term_node(child, source_map)
  })
  {
    id: node_id,
    kind: node.kind,
    label: Renderable::label(node.kind),
    children: Loaded(children),
    selected: false,
    editing: false,
    collapsed: false,
    drop_target: false,
    text_range,
  }
}

///|
/// UI state for building interactive tree nodes
priv struct TreeUIState {
  collapsed_nodes : @immut/hashset.HashSet[NodeId]
  selection : @immut/hashset.HashSet[NodeId]
  editing_node : NodeId?
  drop_target : NodeId?
}

///|
/// Result of a refresh build, including whether the previous node was reused.
priv struct RefreshedInteractiveNode[T] {
  node : InteractiveTreeNode[T]
  reused_previous : Bool
}

///|
/// Lazy preorder index, built on demand.
priv struct LazyPreorder {
  ids : Array[NodeId]
  range_by_root : Map[NodeId, (Int32, Int32)]
}

///|
/// Count projection descendants using fold.
fn[T] count_projection_descendants(node : ProjNode[T]) -> Int32 {
  node.fold((_, child_counts) => {
    1 + child_counts.fold(init=0, (acc, c) => acc + c)
  })
}

///|
/// Editor state for the interactive tree (abstract type: internal indexes and
/// UI state invariants are managed exclusively through its public methods).
struct TreeEditorState[T] {
  /// The interactive tree representation
  tree : InteractiveTreeNode[T]?
  /// Currently selected nodes
  selection : Array[NodeId]
  /// Node being edited inline
  editing_node : NodeId?
  /// Current edit value for inline editing
  edit_value : String
  /// Node being dragged
  dragging : NodeId?
  /// Current drop target
  drop_target : NodeId?
  /// Drop position relative to target
  drop_position : DropPosition?
  /// Set of collapsed node IDs (UI state separate from model, immutable)
  collapsed_nodes : @immut/hashset.HashSet[NodeId]
  /// Currently materialized interactive nodes by ID
  loaded_nodes : Map[NodeId, InteractiveTreeNode[T]]
}

///|
/// Return the root of the materialized interactive tree, if present.
pub fn[T] TreeEditorState::tree(
  self : TreeEditorState[T],
) -> InteractiveTreeNode[T]? {
  self.tree
}

///|
/// Look up a materialized interactive node by ID in O(1).
pub fn[T] TreeEditorState::get(
  self : TreeEditorState[T],
  node_id : NodeId,
) -> InteractiveTreeNode[T]? {
  self.loaded_nodes.get(node_id)
}

///|
/// Return whether `node_id` is currently marked collapsed.
pub fn[T] TreeEditorState::is_collapsed(
  self : TreeEditorState[T],
  node_id : NodeId,
) -> Bool {
  self.collapsed_nodes.contains(node_id)
}

///|
/// Create a new tree editor state
pub fn[T] TreeEditorState::new() -> TreeEditorState[T] {
  {
    tree: None,
    selection: [],
    editing_node: None,
    edit_value: "",
    dragging: None,
    drop_target: None,
    drop_position: None,
    collapsed_nodes: @immut/hashset.empty(),
    loaded_nodes: Map([]),
  }
}

///|
/// Create tree editor state from a projection snapshot.
pub fn[T : TreeNode + Renderable] TreeEditorState::from_projection(
  proj : ProjNode[T]?,
  source_map : SourceMap,
) -> TreeEditorState[T] {
  let collapsed_nodes : @immut/hashset.HashSet[NodeId] = @immut/hashset.empty()
  let ui_state : TreeUIState = {
    collapsed_nodes,
    selection: @immut/hashset.empty(),
    editing_node: None,
    drop_target: None,
  }
  let loaded_nodes : Map[NodeId, InteractiveTreeNode[T]] = Map([])
  let tree = match proj {
    Some(ast) =>
      Some(refresh_node(ast, source_map, ui_state, Map([]), loaded_nodes).node)
    None => None
  }
  {
    tree,
    selection: [],
    editing_node: None,
    edit_value: "",
    dragging: None,
    drop_target: None,
    drop_position: None,
    collapsed_nodes,
    loaded_nodes,
  }
}

///|
pub extend InteractiveChildren with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend InteractiveTreeNode with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend InteractiveTreeNode with Show::{output, to_string}
