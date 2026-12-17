///|
/// Durable workflow graph document. High-frequency UI affordances such as
/// hover, live drag preview, and viewport live outside this value.
#derive(Debug, Eq)
pub(all) struct CanvasDocument {
  nodes : Array[CanvasNode]
  edges : Array[Edge]
  /// Monotonic counter used by the hand-built (non-source) canvas to mint fresh
  /// node ids (`NodeId(next_node_id.to_string())`). Source-backed graphs ignore
  /// it — their identity is the Loom tracker token.
  next_node_id : Int32
}

///|
/// Ephemeral live-drag overlay. Empty positions means no active preview;
/// committed node positions remain in `CanvasDocument` until pointerup.
#derive(Debug, Eq)
pub(all) struct DragPreview {
  positions : Array[NodePosition]
}

///|
pub impl Show for DragPreview with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub impl Default for DragPreview with fn default() -> DragPreview {
  { positions: [], }
}

///|
/// Selection is its own UI input so sparse inspector surfaces can depend on it
/// without reading drag/viewport gesture state.
#derive(Debug, Eq)
pub(all) struct SelectionState {
  selected_nodes : Array[NodeId]
}

///|
pub fn SelectionState::primary(self : SelectionState) -> NodeId? {
  self.selected_nodes.get(0)
}

///|
pub fn selection_from_interaction(
  interaction : InteractionState,
) -> SelectionState {
  { selected_nodes: interaction.selected_nodes.copy(), }
}

///|
pub fn interaction_with_selection(
  interaction : InteractionState,
  selection : SelectionState,
) -> InteractionState {
  { ..interaction, selected_nodes: selection.selected_nodes.copy(), }
}

///|
pub fn default_viewport() -> Viewport {
  Viewport::from_scale(
    origin=try! ScreenPoint::from_xy(x=760.0, y=330.0),
    scale=try! @spatial.Scale::from_double(value=0.75),
  )
}

///|
fn canvas_node_with_preview(
  node : CanvasNode,
  preview : DragPreview,
) -> CanvasNode {
  match find_position(preview.positions, node.id) {
    None => node
    Some(pos) => node.with_position(pos.point)
  }
}

///|
pub fn state_with_preview_nodes(
  state : CanvasState,
  preview : DragPreview,
) -> CanvasState {
  {
    ..state,
    document: {
      ..state.document,
      nodes: state.document.nodes.map(fn(node) {
        canvas_node_with_preview(node, preview)
      }),
    },
  }
}
