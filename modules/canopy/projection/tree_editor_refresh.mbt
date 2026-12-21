// Interactive Tree Editor: Single-pass bottom-up refresh with structural sharing

///|
/// Check whether a node's shallow metadata and UI flags match `previous`.
fn[T] matches_previous_shallow(
  ops : ProjKindOps[T],
  node : ProjNode[T],
  previous : InteractiveTreeNode[T],
  text_range : Range,
  label : String,
  selected : Bool,
  editing : Bool,
  collapsed : Bool,
  drop_target : Bool,
) -> Bool {
  previous.text_range == text_range &&
  previous.selected == selected &&
  previous.editing == editing &&
  previous.collapsed == collapsed &&
  previous.drop_target == drop_target &&
  previous.label == label &&
  (ops.same_kind)(node.kind, previous.kind)
}

///|
/// Single-pass bottom-up refresh that reuses unchanged `InteractiveTreeNode`
/// subtrees in place and populates `new_loaded_nodes` in O(N).
///
/// `expected_prev` carries the positional child from the previous tree so
/// unchanged subtrees avoid `previous_nodes` hash lookups; `children` arrays
/// are only allocated lazily if a child actually changes.
fn[T] refresh_node(
  ops : ProjKindOps[T],
  node : ProjNode[T],
  source_map : SourceMap,
  ui_state : TreeUIState,
  previous_nodes : Map[NodeId, InteractiveTreeNode[T]],
  new_loaded_nodes : Map[NodeId, InteractiveTreeNode[T]],
  expected_prev~ : InteractiveTreeNode[T]? = None,
) -> RefreshedInteractiveNode[T] {
  let node_id = node.id()
  let text_range = match source_map.get(node_id) {
    Some(range) => range
    None => Range::new(node.start, node.end)
  }
  let collapsed = ui_state.collapsed_nodes.contains(node_id)
  let selected = ui_state.selection.contains(node_id)
  let editing = match ui_state.editing_node {
    Some(id) => id == node_id
    None => false
  }
  let drop_target = match ui_state.drop_target {
    Some(id) => id == node_id
    None => false
  }
  let label = (ops.label)(node.kind)
  let previous_node = match expected_prev {
    Some(prev) if prev.id == node_id => Some(prev)
    _ => previous_nodes.get(node_id)
  }
  if collapsed {
    let mut descendant_count = 0
    for child in node.children {
      descendant_count += count_projection_descendants(child)
    }
    match previous_node {
      Some(previous) =>
        match previous.children {
          Elided(prev_count) if prev_count == descendant_count &&
            matches_previous_shallow(
              ops, node, previous, text_range, label, selected, editing, collapsed,
              drop_target,
            ) => {
            new_loaded_nodes[node_id] = previous
            return { node: previous, reused_previous: true, }
          }
          _ => ()
        }
      None => ()
    }
    let refreshed : InteractiveTreeNode[T] = {
      id: node_id,
      kind: node.kind,
      label,
      children: Elided(descendant_count),
      selected,
      editing,
      collapsed,
      drop_target,
      text_range,
    }
    new_loaded_nodes[node_id] = refreshed
    { node: refreshed, reused_previous: false, }
  } else {
    let previous_loaded_children = match previous_node {
      Some(previous) =>
        match previous.children {
          Loaded(prev_children) if prev_children.length() ==
            node.children.length() => Some(prev_children)
          _ => None
        }
      None => None
    }
    let mut children_opt : Array[InteractiveTreeNode[T]]? = match
      previous_loaded_children {
      Some(_) => None
      None => Some(Array(capacity=node.children.length()))
    }
    for child_index, child in node.children {
      let expected_child = match previous_loaded_children {
        Some(prev_children) => Some(prev_children[child_index])
        None => None
      }
      let child_result = refresh_node(
        ops,
        child,
        source_map,
        ui_state,
        previous_nodes,
        new_loaded_nodes,
        expected_prev=expected_child,
      )
      match children_opt {
        Some(children) => children.push(child_result.node)
        None =>
          match previous_loaded_children {
            Some(prev_children) =>
              if !child_result.reused_previous ||
                prev_children[child_index].id != child_result.node.id {
                let children : Array[InteractiveTreeNode[T]] = Array(
                  capacity=node.children.length(),
                )
                for i in 0..<child_index {
                  children.push(prev_children[i])
                }
                children.push(child_result.node)
                children_opt = Some(children)
              }
            None => ()
          }
      }
    }
    match (previous_node, children_opt) {
      (Some(previous), None) if matches_previous_shallow(
          ops, node, previous, text_range, label, selected, editing, collapsed, drop_target,
        ) => {
        new_loaded_nodes[node_id] = previous
        { node: previous, reused_previous: true, }
      }
      _ => {
        let children = match (children_opt, previous_loaded_children) {
          (Some(c), _) => c
          (None, Some(prev_children)) => prev_children
          (None, None) => []
        }
        let refreshed : InteractiveTreeNode[T] = {
          id: node_id,
          kind: node.kind,
          label,
          children: Loaded(children),
          selected,
          editing,
          collapsed,
          drop_target,
          text_range,
        }
        new_loaded_nodes[node_id] = refreshed
        { node: refreshed, reused_previous: false, }
      }
    }
  }
}

///|
/// Refresh tree from projection while preserving UI state (collapsed nodes).
/// Also prunes stale IDs from UI state that no longer exist in the tree.
pub fn[T] TreeEditorState::refresh(
  self : TreeEditorState[T],
  ops : ProjKindOps[T],
  proj : ProjNode[T]?,
  source_map : SourceMap,
) -> TreeEditorState[T] {
  match proj {
    Some(ast) => {
      let selection_set = @immut/hashset.from_iter(self.selection.iter())
      let ui_state : TreeUIState = {
        collapsed_nodes: self.collapsed_nodes,
        selection: selection_set,
        editing_node: self.editing_node,
        drop_target: self.drop_target,
      }
      let new_loaded_nodes : Map[NodeId, InteractiveTreeNode[T]] = Map(
        [],
        capacity=self.loaded_nodes.length(),
      )
      let tree = Some(
        refresh_node(
          ops,
          ast,
          source_map,
          ui_state,
          self.loaded_nodes,
          new_loaded_nodes,
          expected_prev=self.tree,
        ).node,
      )
      // Prune stale UI state using new_loaded_nodes.
      // collapsed_nodes is NOT pruned — stale entries are harmless.
      let selection = self.selection.filter(fn(id) {
        new_loaded_nodes.get(id) is Some(_)
      })
      let editing_node = self.editing_node.filter(fn(id) {
        new_loaded_nodes.get(id) is Some(_)
      })
      let edit_value = if editing_node is None && self.editing_node is Some(_) {
        ""
      } else {
        self.edit_value
      }
      let dragging = self.dragging.filter(fn(id) {
        new_loaded_nodes.get(id) is Some(_)
      })
      let drop_target = self.drop_target.filter(fn(id) {
        new_loaded_nodes.get(id) is Some(_)
      })
      let drop_position = if drop_target is None {
        None
      } else {
        self.drop_position
      }
      {
        tree,
        selection,
        editing_node,
        edit_value,
        dragging,
        drop_target,
        drop_position,
        collapsed_nodes: self.collapsed_nodes,
        loaded_nodes: new_loaded_nodes,
      }
    }
    None =>
      {
        ..self,
        tree: None,
        selection: [],
        editing_node: None,
        edit_value: "",
        dragging: None,
        drop_target: None,
        drop_position: None,
        loaded_nodes: Map([]),
      }
  }
}

///|
/// Expand a node and hydrate its children from the current projection snapshot
/// when the expanded branch is currently elided.
pub fn[T] TreeEditorState::expand_node(
  self : TreeEditorState[T],
  ops : ProjKindOps[T],
  node_id : NodeId,
  proj : ProjNode[T]?,
  source_map : SourceMap,
) -> TreeEditorState[T] {
  match self.loaded_nodes.get(node_id) {
    Some(current_node) =>
      match current_node.children {
        Elided(_) => self.hydrate_subtree(ops, node_id, proj, source_map)
        Loaded(_) => self.apply_edit(Expand(node_id~))
      }
    None => self
  }
}

///|
/// Rebuild a single materialized subtree from the current projection snapshot.
/// This still does an O(n) `get_node_in_tree(...)` lookup and is intended for
/// one-off expand hydration, not bulk expand-all.
fn[T] TreeEditorState::hydrate_subtree(
  self : TreeEditorState[T],
  ops : ProjKindOps[T],
  node_id : NodeId,
  proj : ProjNode[T]?,
  source_map : SourceMap,
) -> TreeEditorState[T] {
  match (self.tree, proj, self.loaded_nodes.get(node_id)) {
    (Some(tree), Some(proj), Some(current_node)) =>
      match current_node.children {
        Loaded(_) => self
        Elided(_) =>
          match @core.get_node_in_tree(proj, node_id) {
            Some(proj_node) => {
              let collapsed_nodes = self.collapsed_nodes.remove(node_id)
              let ui_state : TreeUIState = {
                collapsed_nodes,
                selection: @immut/hashset.from_iter(self.selection.iter()),
                editing_node: self.editing_node,
                drop_target: self.drop_target,
              }
              let subtree_loaded_nodes : Map[NodeId, InteractiveTreeNode[T]] = Map([],
              )
              let hydrated = refresh_node(
                ops,
                proj_node,
                source_map,
                ui_state,
                self.loaded_nodes,
                subtree_loaded_nodes,
                expected_prev=Some(current_node),
              )
              let (updated_tree, changed_nodes) = replace_loaded_subtree(
                Some(tree),
                node_id,
                hydrated.node,
              )
              let loaded_nodes = replace_loaded_nodes_for_subtree(
                self.loaded_nodes,
                collect_subtree_ids(self, node_id),
                subtree_loaded_nodes,
                changed_nodes,
              )
              { ..self, tree: updated_tree, collapsed_nodes, loaded_nodes, }
            }
            None => self
          }
      }
    _ => self
  }
}
