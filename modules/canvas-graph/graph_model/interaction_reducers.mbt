///|
fn update_pan_start(state : CanvasState, pointer : ScreenPoint) -> CanvasState {
  let pan = @spatial.Pan::start(viewport=state.viewport, pointer~)
  {
    ..state,
    interaction: { ..state.interaction, gesture: Panning(pan, did_move=false), },
  }
}

///|
/// Pan is computed as an absolute offset from the captured snapshot.
pub fn update_pan_move(
  state : CanvasState,
  pointer : ScreenPoint,
) -> CanvasState {
  match state.interaction.gesture {
    Panning(pan, did_move~) => {
      let next_viewport = pan.viewport_at(pointer) catch {
        @spatial.CoordinateError::NonFinite => return state
      }
      let start = pan.start_pointer()
      let moved = did_move ||
        pointer.x() != start.x() ||
        pointer.y() != start.y()
      {
        ..state,
        viewport: next_viewport,
        interaction: {
          ..state.interaction,
          gesture: Panning(pan, did_move=moved),
        },
      }
    }
    _ => state
  }
}

///|
/// Apply an absolute viewport scale while keeping a screen anchor fixed.
///
/// Device-specific camera input must be normalized before reaching this
/// semantic reducer. Equal viewports are not actions, so clamped or repeated
/// inputs do not grow the action log.
pub fn update_viewport_scale_around(
  state : CanvasState,
  absolute_scale : @spatial.Scale,
  anchor : ScreenPoint,
) -> CanvasState {
  guard state.viewport.scale() != absolute_scale else { return state }
  let new_viewport = state.viewport.with_scale_around(anchor~, absolute_scale~) catch {
    @spatial.CoordinateError::NonFinite => return state
  }
  if new_viewport == state.viewport {
    state
  } else {
    record_action(
      { ..state, viewport: new_viewport, },
      SetViewport(new_viewport),
    )
  }
}

///|
/// Dispatch a typed pointer-down event to pan or drag.
pub fn update_pointer_down(
  state : CanvasState,
  node_id : NodeId?,
  screen : ScreenPoint,
) -> CanvasState raise @spatial.CoordinateError {
  match node_id {
    None => update_pan_start(state, screen)
    Some(id) =>
      update_node_drag_start(state, id, state.viewport.screen_to_world(screen))
  }
}

///|
/// Start an edge-creation gesture from a specific output port.
pub fn update_connect_start(
  state : CanvasState,
  node_id : NodeId,
  port_id : String,
  pointer : WorldPoint,
) -> CanvasState {
  match find_node(state.document.nodes, node_id) {
    None => state
    Some(node) =>
      match port_type_by_id(node.outputs, port_id) {
        None => state
        Some(_) => {
          let conn = ConnectState::from_parts(
            from_node=node_id,
            from_port=port_id,
            cursor=pointer,
          )
          {
            ..state,
            interaction: {
              ..state.interaction,
              gesture: Connecting(conn, did_move=false),
            },
          }
        }
      }
  }
}

///|
pub fn update_connect_move(
  state : CanvasState,
  pointer : WorldPoint,
) -> CanvasState {
  match state.interaction.gesture {
    Connecting(conn, ..) =>
      {
        ..state,
        interaction: {
          ..state.interaction,
          gesture: Connecting(conn.with_cursor(pointer), did_move=true),
        },
      }
    _ => state
  }
}

///|
fn workflow_node_kind_from_key(key : String) -> WorkflowNodeKind {
  match key {
    "timer" => TimerTrigger
    "http" => HttpRequest
    "formatter" => DataFormatter
    "condition" => ConditionalBranch
    "loop" => Loop
    "parallel" => Parallel
    _ => Custom("Custom step")
  }
}

///|
pub fn workflow_add_node(
  state : CanvasState,
  kind_key : String,
  position : WorldPoint,
) -> CanvasState {
  let node = make_workflow_node(
    NodeId(state.document.next_node_id.to_string()),
    workflow_node_kind_from_key(kind_key),
    position,
  )
  record_action(state, AddNode(node))
}

///|
/// Commit an in-flight connection if released over a compatible target port,
/// otherwise drop it.
fn update_connect_end(
  state : CanvasState,
  conn : ConnectState,
  target : NodeId?,
  target_port : String?,
) -> CanvasState {
  let action_state = match (target, target_port) {
    (Some(t), Some(port_id)) =>
      match find_node(state.document.nodes, t) {
        Some(target_node) =>
          match port_type_by_id(target_node.inputs, port_id) {
            Some(_) =>
              record_action(
                state,
                ConnectPorts(conn.from_node, conn.from_port, t, port_id),
              )
            None => state
          }
        None => state
      }
    _ => state
  }
  {
    ..action_state,
    interaction: { ..action_state.interaction, gesture: Idle, },
  }
}

///|
/// Compute a drag preview at a typed world pointer position.
pub fn drag_preview_from_move(
  drag : @spatial.Drag[NodeId],
  pointer : WorldPoint,
) -> DragPreview raise @spatial.CoordinateError {
  { positions: drag.positions_at(pointer), }
}

///|
fn drag_ids_for_node(state : CanvasState, node_id : NodeId) -> Array[NodeId] {
  if state.interaction.selected_nodes.contains(node_id) {
    state.interaction.selected_nodes.copy()
  } else {
    [node_id]
  }
}

///|
fn update_node_drag_start(
  state : CanvasState,
  node_id : NodeId,
  pointer : WorldPoint,
) -> CanvasState {
  match find_node(state.document.nodes, node_id) {
    None => state
    Some(_) => {
      let positions = drag_ids_for_node(state, node_id).filter_map(drag_id => {
        match find_node(state.document.nodes, drag_id) {
          None => None
          Some(node) =>
            Some(
              @spatial.ItemPosition::from_id_and_point(
                id=drag_id,
                point=node.position(),
              ),
            )
        }
      })
      let snapshot : ReadOnlyArray[@spatial.ItemPosition[NodeId]] = ReadOnlyArray::from_array(
        positions[:],
      )
      let drag = @spatial.Drag::start(positions=snapshot, pointer~)
      {
        ..state,
        interaction: {
          ..state.interaction,
          gesture: Dragging(drag, did_move=false),
        },
      }
    }
  }
}

///|
fn final_drag_positions(
  state : CanvasState,
  drag : @spatial.Drag[NodeId],
) -> Array[NodePosition] {
  drag
  .initial_ids()
  .filter_map(node_id => {
    match find_node(state.document.nodes, node_id) {
      None => None
      Some(node) =>
        Some(
          @spatial.ItemPosition::from_id_and_point(
            id=node.id,
            point=node.position(),
          ),
        )
    }
  })
}

///|
fn toggle_selection(nodes : Array[NodeId], id : NodeId) -> Array[NodeId] {
  if nodes.contains(id) {
    nodes.filter(fn(n) { n != id })
  } else {
    [..nodes, id]
  }
}

///|
fn selection_after_click(
  state : CanvasState,
  hovered : NodeId?,
  additive : Bool,
) -> Array[NodeId] {
  match hovered {
    None => if additive { state.interaction.selected_nodes.copy() } else { [] }
    Some(id) =>
      if additive {
        toggle_selection(state.interaction.selected_nodes, id)
      } else {
        [id]
      }
  }
}

///|
/// Handle pointer release. `node_id` is the canvas node under the pointer,
/// or `None` if released over the background.
pub fn update_pointer_up(
  state : CanvasState,
  node_id : NodeId?,
  target_port_id : String?,
  additive : Bool,
) -> CanvasState {
  let next_state = match state.interaction.gesture {
    Connecting(conn, ..) =>
      return update_connect_end(state, conn, node_id, target_port_id)
    Dragging(drag, did_move=true) => {
      let positions = final_drag_positions(state, drag)
      if positions.length() == 0 {
        state
      } else {
        record_action(state, MoveNodes(positions))
      }
    }
    Panning(_, did_move=true) =>
      record_action(state, SetViewport(state.viewport))
    Dragging(_, did_move=false) | Panning(_, did_move=false) => {
      let nodes = selection_after_click(state, node_id, additive)
      record_action(state, SelectNodes(nodes))
    }
    Idle => state
  }
  { ..next_state, interaction: { ..next_state.interaction, gesture: Idle, }, }
}

///|
/// Handle browser interruption without committing a drag, connection, or click.
/// A moved pan has already changed the live viewport, so preserve it and record
/// one final viewport action before clearing the transient gesture state.
pub fn update_pointer_interrupt(state : CanvasState) -> CanvasState {
  let action_state = match state.interaction.gesture {
    Panning(_, did_move=true) =>
      record_action(state, SetViewport(state.viewport))
    _ => state
  }
  {
    ..action_state,
    interaction: { ..action_state.interaction, gesture: Idle, },
  }
}
