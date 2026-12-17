///|
using @spatial {type ScreenPoint, type WorldPoint, type Viewport}

///|
// v2: NodeId/EdgeId wire encoding is a JSON string (the projection token), not
// the v1 positional integer. The decode gate below rejects v1 payloads, so the
// bump keeps "version" an honest, single-meaning format marker.
const GRAPH_OPERATION_VERSION : Int32 = 2

///|
/// Stable identity for graph nodes in the canvas model. For source-backed
/// graphs this is the Loom `ProjectionIdentityTracker` token (`GraphNode::id()`,
/// e.g. `"node#0:osc"`); for the hand-built canvas it is a minted string
/// (`"7"`, `"8"`, ...). It is the only cross-frame node identity.
#derive(Debug, Eq)
pub(all) struct NodeId(String)

///|
pub fn NodeId::to_string(self : NodeId) -> String {
  let NodeId(s) = self
  s
}

///|
pub impl Show for NodeId with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub impl ToJson for NodeId with fn to_json(self) {
  Json(self.to_string())
}

///|
pub impl @json.FromJson for NodeId with fn from_json(json, path) {
  match json {
    Json::String(s) => NodeId(s)
    _ => raise @json.JsonDecodeError((path, "NodeId: expected JSON string"))
  }
}

///|
/// Identity for a typed connection, derived deterministically from its
/// endpoints — `(source, source_port, target, target_port)` — so no allocator
/// or registry is needed. `source_port` is included so two edges from distinct
/// output ports of one source to the same target port do not collide.
#derive(Debug, Eq)
pub(all) struct EdgeId(String)

///|
pub fn EdgeId::from_edge(
  source : NodeId,
  source_port : String,
  target : NodeId,
  target_port : String,
) -> EdgeId {
  EdgeId(
    source.to_string() +
    "|" +
    source_port +
    "|" +
    target.to_string() +
    "|" +
    target_port,
  )
}

///|
pub fn EdgeId::to_string(self : EdgeId) -> String {
  let EdgeId(s) = self
  s
}

///|
pub impl Show for EdgeId with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub impl ToJson for EdgeId with fn to_json(self) {
  Json(self.to_string())
}

///|
pub impl @json.FromJson for EdgeId with fn from_json(json, path) {
  match json {
    Json::String(s) => EdgeId(s)
    _ => raise @json.JsonDecodeError((path, "EdgeId: expected JSON string"))
  }
}

///|
/// Logical data carried by workflow ports. `Any` is reserved for custom nodes
/// and future adapters; built-in workflow nodes use concrete types.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum PortType {
  Flow
  Text
  Number
  Boolean
  Json
  Any
}

///|
pub impl Show for PortType with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
/// Port metadata shared by render DTOs and graph operations. Prefer the
/// `port` constructor so new optional capabilities receive their defaults.
#derive(Debug, Eq)
pub struct PortDef {
  id : String
  label : String
  port_type : PortType
  /// Input ports with this flag accept multiple distinct incoming edges.
  /// Output ports carry the field for one shared port shape, but validation
  /// only consults it on target input ports.
  allows_fan_in : Bool
}

///|
pub impl Show for PortDef with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub impl ToJson for PortDef with fn to_json(self) {
  let fields : Map[String, Json] = Map([])
  fields["id"] = Json(self.id)
  fields["label"] = Json(self.label)
  fields["port_type"] = Json(self.port_type)
  if self.allows_fan_in {
    fields["allows_fan_in"] = Json(true)
  }
  Json::object(fields)
}

///|
pub impl @json.FromJson for PortDef with fn from_json(json, path) {
  let fields = match json {
    Json::Object(fields) => fields
    _ => raise @json.JsonDecodeError((path, "PortDef: expected JSON object"))
  }
  let port_type : PortType = @json.from_json(
    require_json_field(fields, path, "port_type", "PortDef"),
    path=path.add_key("port_type"),
  )
  let allows_fan_in = match fields.get("allows_fan_in") {
    None => false
    Some(Json::True) => true
    Some(Json::False) => false
    Some(_) =>
      raise @json.JsonDecodeError(
        (
          path.add_key("allows_fan_in"),
          "PortDef: 'allows_fan_in' must be a boolean",
        ),
      )
  }
  {
    id: json_string_field(fields, path, "id", "PortDef"),
    label: json_string_field(fields, path, "label", "PortDef"),
    port_type,
    allows_fan_in,
  }
}

///|
/// Built-in workflow templates. `Custom` keeps the canvas extensible without
/// hard-coding application-specific integrations into the visual layer.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum WorkflowNodeKind {
  TimerTrigger
  HttpRequest
  DataFormatter
  ConditionalBranch
  Loop
  Parallel
  Custom(String)
}

///|
pub impl Show for WorkflowNodeKind with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
/// Visual kind of a node. The canvas stays generic by representing application
/// behavior through workflow metadata rather than embedding executor logic here.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum NodeKind {
  /// Workflow step rendered with typed ports and validation state.
  Workflow(WorkflowNodeKind)
}

///|
pub impl Show for NodeKind with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
/// Node dimensions are finite and non-negative. Zero dimensions are valid for
/// collapsed or not-yet-measured layout.
#derive(Eq, Debug)
pub(all) suberror NodeSizeError {
  /// The width is NaN or positive/negative infinity.
  NonFiniteWidth
  /// The height is NaN or positive/negative infinity.
  NonFiniteHeight
  /// The width is negative.
  NegativeWidth
  /// The height is negative.
  NegativeHeight
}

///|
#valtype
#derive(Debug, Eq)
pub struct NodeSize {
  priv width : Double
  priv height : Double
}

///|
/// Construct graph-specific node dimensions.
pub fn NodeSize::from_wh(
  width~ : Double,
  height~ : Double,
) -> NodeSize raise NodeSizeError {
  guard !width.is_nan() && !width.is_inf() else {
    raise NodeSizeError::NonFiniteWidth
  }
  guard !height.is_nan() && !height.is_inf() else {
    raise NodeSizeError::NonFiniteHeight
  }
  guard width >= 0.0 else { raise NodeSizeError::NegativeWidth }
  guard height >= 0.0 else { raise NodeSizeError::NegativeHeight }
  { width, height, }
}

///|
pub fn NodeSize::width(self : NodeSize) -> Double {
  self.width
}

///|
pub fn NodeSize::height(self : NodeSize) -> Double {
  self.height
}

///|
/// A graph node position is the spatial item-position shape specialized to
/// graph node identities. JSON conversion remains owned by this package.
pub type NodePosition = @spatial.ItemPosition[NodeId]

///|
/// A single node on the canvas. Coordinates are in world space. The visual
/// editor owns layout and display state; executable behavior lives in a future
/// compiler/execution layer keyed by `kind` and ports.
#derive(Debug, Eq)
pub(all) struct CanvasNode {
  id : NodeId
  priv position : WorldPoint
  priv size : NodeSize
  kind : NodeKind
  title : String
  subtitle : String
  inputs : Array[PortDef]
  outputs : Array[PortDef]
  configured : Bool
}

///|
pub fn CanvasNode::from_parts(
  id~ : NodeId,
  position~ : WorldPoint,
  size~ : NodeSize,
  kind~ : NodeKind,
  title~ : String,
  subtitle~ : String,
  inputs~ : Array[PortDef],
  outputs~ : Array[PortDef],
  configured~ : Bool,
) -> CanvasNode {
  { id, position, size, kind, title, subtitle, inputs, outputs, configured, }
}

///|
pub fn CanvasNode::position(self : CanvasNode) -> WorldPoint {
  self.position
}

///|
pub fn CanvasNode::size(self : CanvasNode) -> NodeSize {
  self.size
}

///|
pub fn CanvasNode::with_position(
  self : CanvasNode,
  position : WorldPoint,
) -> CanvasNode {
  { ..self, position, }
}

///|
pub impl Show for CanvasNode with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
/// Serializable user actions. UI event handlers translate pointer/menu events
/// into these values before committing graph or session-state changes.
#derive(Debug, Eq)
pub(all) enum WorkflowAction {
  AddNode(CanvasNode)
  MoveNodes(Array[NodePosition])
  ConnectPorts(NodeId, String, NodeId, String)
  DisconnectPorts(NodeId, String, NodeId, String)
  DeleteNodes(Array[NodeId])
  RenameNode(NodeId, String)
  SetNodeParam(NodeId, String, String)
  SelectNodes(Array[NodeId])
  SetViewport(Viewport)
}

///|
pub impl Show for WorkflowAction with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
/// Versioned graph operation wrapper. `WorkflowAction` remains the canvas
/// action payload for this first extraction; this envelope is the
/// replay/serialization boundary.
#derive(Debug, Eq)
pub struct GraphOperation {
  priv version : Int32
  priv action : WorkflowAction
}

///|
pub impl Show for GraphOperation with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub fn GraphOperation::GraphOperation(
  action : WorkflowAction,
) -> GraphOperation {
  { version: GRAPH_OPERATION_VERSION, action, }
}

///|
pub fn GraphOperation::version(self : GraphOperation) -> Int32 {
  self.version
}

///|
pub fn GraphOperation::action(self : GraphOperation) -> WorkflowAction {
  self.action
}

///|
fn require_json_field(
  fields : Map[String, Json],
  path : @json.JsonPath,
  key : String,
  owner : String,
) -> Json raise @json.JsonDecodeError {
  match fields.get(key) {
    Some(value) => value
    None =>
      raise @json.JsonDecodeError(
        (path.add_key(key), "\{owner}: missing '\{key}' field"),
      )
  }
}

///|
fn json_number_field(
  fields : Map[String, Json],
  path : @json.JsonPath,
  key : String,
  owner : String,
) -> Int32 raise @json.JsonDecodeError {
  match require_json_field(fields, path, key, owner) {
    Json::Number(n, ..) => n.to_int()
    _ =>
      raise @json.JsonDecodeError(
        (path.add_key(key), "\{owner}: '\{key}' must be a number"),
      )
  }
}

///|
fn json_string_field(
  fields : Map[String, Json],
  path : @json.JsonPath,
  key : String,
  owner : String,
) -> String raise @json.JsonDecodeError {
  match require_json_field(fields, path, key, owner) {
    Json::String(s) => s
    _ =>
      raise @json.JsonDecodeError(
        (path.add_key(key), "\{owner}: '\{key}' must be a string"),
      )
  }
}

///|
pub impl ToJson for GraphOperation with fn to_json(self) {
  let fields : Map[String, Json] = Map([])
  fields["version"] = Json(self.version)
  match self.action {
    AddNode(node) => {
      fields["type"] = Json("AddNode")
      fields["node"] = Json(canvas_node_to_wire(node))
    }
    MoveNodes(positions) => {
      fields["type"] = Json("MoveNodes")
      fields["positions"] = Json(positions.map(node_position_to_wire))
    }
    ConnectPorts(source, source_port, target, target_port) => {
      fields["type"] = Json("ConnectPorts")
      fields["source"] = Json(source)
      fields["source_port"] = Json(source_port)
      fields["target"] = Json(target)
      fields["target_port"] = Json(target_port)
    }
    DisconnectPorts(source, source_port, target, target_port) => {
      fields["type"] = Json("DisconnectPorts")
      fields["source"] = Json(source)
      fields["source_port"] = Json(source_port)
      fields["target"] = Json(target)
      fields["target_port"] = Json(target_port)
    }
    DeleteNodes(nodes) => {
      fields["type"] = Json("DeleteNodes")
      fields["nodes"] = Json(nodes)
    }
    RenameNode(node_id, name) => {
      fields["type"] = Json("RenameNode")
      fields["node_id"] = Json(node_id)
      fields["name"] = Json(name)
    }
    SetNodeParam(node_id, parameter, value) => {
      fields["type"] = Json("SetNodeParam")
      fields["node_id"] = Json(node_id)
      fields["parameter"] = Json(parameter)
      fields["value"] = Json(value)
    }
    SelectNodes(nodes) => {
      fields["type"] = Json("SelectNodes")
      fields["nodes"] = Json(nodes)
    }
    SetViewport(viewport) => {
      fields["type"] = Json("SetViewport")
      fields["viewport"] = viewport_to_json(viewport)
    }
  }
  Json::object(fields)
}

///|
pub impl @json.FromJson for GraphOperation with fn from_json(json, path) {
  let fields = match json {
    Json::Object(fields) => fields
    _ =>
      raise @json.JsonDecodeError(
        (path, "GraphOperation: expected JSON object"),
      )
  }
  let version = json_number_field(fields, path, "version", "GraphOperation")
  if version != GRAPH_OPERATION_VERSION {
    raise @json.JsonDecodeError(
      (
        path.add_key("version"),
        "GraphOperation: unsupported version \{version}",
      ),
    )
  }
  let type_name = json_string_field(fields, path, "type", "GraphOperation")
  let action = match type_name {
    "AddNode" => {
      let node_wire : CanvasNodeWire = @json.from_json(
        require_json_field(fields, path, "node", "AddNode"),
        path=path.add_key("node"),
      )
      WorkflowAction::AddNode(
        canvas_node_from_wire(node_wire, path.add_key("node")),
      )
    }
    "MoveNodes" => {
      let position_wires : Array[NodePositionWire] = @json.from_json(
        require_json_field(fields, path, "positions", "MoveNodes"),
        path=path.add_key("positions"),
      )
      let positions = position_wires.mapi((index, wire) => {
        node_position_from_wire(
          wire,
          path.add_key("positions").add_index(index),
        )
      })
      WorkflowAction::MoveNodes(positions)
    }
    "ConnectPorts" => {
      let source = NodeId(
        json_string_field(fields, path, "source", "ConnectPorts"),
      )
      let source_port = json_string_field(
        fields, path, "source_port", "ConnectPorts",
      )
      let target = NodeId(
        json_string_field(fields, path, "target", "ConnectPorts"),
      )
      let target_port = json_string_field(
        fields, path, "target_port", "ConnectPorts",
      )
      WorkflowAction::ConnectPorts(source, source_port, target, target_port)
    }
    "DisconnectPorts" => {
      let source = NodeId(
        json_string_field(fields, path, "source", "DisconnectPorts"),
      )
      let source_port = json_string_field(
        fields, path, "source_port", "DisconnectPorts",
      )
      let target = NodeId(
        json_string_field(fields, path, "target", "DisconnectPorts"),
      )
      let target_port = json_string_field(
        fields, path, "target_port", "DisconnectPorts",
      )
      WorkflowAction::DisconnectPorts(source, source_port, target, target_port)
    }
    "DeleteNodes" => {
      let nodes : Array[NodeId] = @json.from_json(
        require_json_field(fields, path, "nodes", "DeleteNodes"),
        path=path.add_key("nodes"),
      )
      WorkflowAction::DeleteNodes(nodes)
    }
    "RenameNode" => {
      let node_id = NodeId(
        json_string_field(fields, path, "node_id", "RenameNode"),
      )
      let name = json_string_field(fields, path, "name", "RenameNode")
      WorkflowAction::RenameNode(node_id, name)
    }
    "SetNodeParam" => {
      let node_id = NodeId(
        json_string_field(fields, path, "node_id", "SetNodeParam"),
      )
      let parameter = json_string_field(
        fields, path, "parameter", "SetNodeParam",
      )
      let value = json_string_field(fields, path, "value", "SetNodeParam")
      WorkflowAction::SetNodeParam(node_id, parameter, value)
    }
    "SelectNodes" => {
      let nodes : Array[NodeId] = @json.from_json(
        require_json_field(fields, path, "nodes", "SelectNodes"),
        path=path.add_key("nodes"),
      )
      WorkflowAction::SelectNodes(nodes)
    }
    "SetViewport" => {
      let viewport = viewport_from_json(
        require_json_field(fields, path, "viewport", "SetViewport"),
        path.add_key("viewport"),
      )
      WorkflowAction::SetViewport(viewport)
    }
    _ =>
      raise @json.JsonDecodeError(
        (path.add_key("type"), "GraphOperation: unknown type '\{type_name}'"),
      )
  }
  { version, action, }
}

///|
/// A typed connection between two workflow ports.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct Edge {
  id : EdgeId
  source : NodeId
  source_port : String
  target : NodeId
  target_port : String
}

///|
pub fn Edge::from_endpoints(
  source : NodeId,
  source_port : String,
  target : NodeId,
  target_port : String,
) -> Edge {
  {
    id: EdgeId::from_edge(source, source_port, target, target_port),
    source,
    source_port,
    target,
    target_port,
  }
}

///|
pub impl Show for Edge with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
/// In-flight connection started from a node's output handle.
/// The cursor is a validated world-space point.
#derive(Debug, Eq)
pub(all) struct ConnectState {
  from_node : NodeId
  from_port : String
  priv cursor : WorldPoint
}

///|
pub fn ConnectState::from_parts(
  from_node~ : NodeId,
  from_port~ : String,
  cursor~ : WorldPoint,
) -> ConnectState {
  { from_node, from_port, cursor, }
}

///|
pub fn ConnectState::cursor(self : ConnectState) -> WorldPoint {
  self.cursor
}

///|
pub fn ConnectState::with_cursor(
  self : ConnectState,
  cursor : WorldPoint,
) -> ConnectState {
  { ..self, cursor, }
}

///|
pub impl Show for ConnectState with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
/// Mutually exclusive active pointer gesture. Encoding gestures as a sum type
/// makes overlapping gestures or orphaned `did_move` / `pointer_down` flags
/// unrepresentable.
#derive(Debug, Eq)
pub(all) enum PointerGesture {
  Idle
  Dragging(@spatial.Drag[NodeId], did_move~ : Bool)
  Panning(@spatial.Pan, did_move~ : Bool)
  Connecting(ConnectState, did_move~ : Bool)
}

///|
pub fn PointerGesture::is_active(self : PointerGesture) -> Bool {
  match self {
    Idle => false
    Dragging(_, ..) | Panning(_, ..) | Connecting(_, ..) => true
  }
}

///|
pub impl Show for PointerGesture with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
#derive(Debug, Eq)
pub(all) struct InteractionState {
  gesture : PointerGesture
  selected_nodes : Array[NodeId]
}

///|
pub fn InteractionState::primary_selected(self : InteractionState) -> NodeId? {
  self.selected_nodes.get(0)
}

///|
pub fn InteractionState::connecting(self : InteractionState) -> ConnectState? {
  match self.gesture {
    Connecting(conn, ..) => Some(conn)
    _ => None
  }
}

///|
pub impl Show for InteractionState with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
#derive(Debug)
pub(all) struct CanvasState {
  viewport : Viewport
  document : CanvasDocument
  interaction : InteractionState
  action_log : Array[GraphOperation]
}

///|
pub impl Show for CanvasState with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub fn port(
  id : String,
  label : String,
  port_type : PortType,
  allows_fan_in~ : Bool = false,
) -> PortDef {
  { id, label, port_type, allows_fan_in, }
}

///|
pub fn make_workflow_node(
  id : NodeId,
  kind : WorkflowNodeKind,
  position : WorldPoint,
) -> CanvasNode {
  match kind {
    TimerTrigger =>
      CanvasNode::from_parts(
        id~,
        position~,
        size=try! NodeSize::from_wh(width=244.0, height=132.0),
        kind=NodeKind::Workflow(TimerTrigger),
        title="Timer trigger",
        subtitle="Starts a workflow on a schedule",
        inputs=[],
        outputs=[port("tick", "tick", Flow)],
        configured=true,
      )
    HttpRequest =>
      CanvasNode::from_parts(
        id~,
        position~,
        size=try! NodeSize::from_wh(width=260.0, height=148.0),
        kind=NodeKind::Workflow(HttpRequest),
        title="HTTP request",
        subtitle="Call an API and emit JSON",
        inputs=[port("in", "flow", Flow)],
        outputs=[port("json", "JSON", Json)],
        configured=false,
      )
    DataFormatter =>
      CanvasNode::from_parts(
        id~,
        position~,
        size=try! NodeSize::from_wh(width=260.0, height=148.0),
        kind=NodeKind::Workflow(DataFormatter),
        title="Format data",
        subtitle="Map JSON fields into text",
        inputs=[port("json", "JSON", Json)],
        outputs=[port("text", "text", Text)],
        configured=true,
      )
    ConditionalBranch =>
      CanvasNode::from_parts(
        id~,
        position~,
        size=try! NodeSize::from_wh(width=270.0, height=156.0),
        kind=NodeKind::Workflow(ConditionalBranch),
        title="Condition",
        subtitle="Route items by a boolean rule",
        inputs=[port("text", "text", Text), port("rule", "rule", Boolean)],
        outputs=[port("true", "true", Flow), port("false", "false", Flow)],
        configured=true,
      )
    Loop =>
      CanvasNode::from_parts(
        id~,
        position~,
        size=try! NodeSize::from_wh(width=244.0, height=132.0),
        kind=NodeKind::Workflow(Loop),
        title="Loop",
        subtitle="Repeat work over a collection",
        inputs=[port("items", "items", Json)],
        outputs=[port("each", "each", Json), port("count", "count", Number)],
        configured=true,
      )
    Parallel =>
      CanvasNode::from_parts(
        id~,
        position~,
        size=try! NodeSize::from_wh(width=244.0, height=132.0),
        kind=NodeKind::Workflow(Parallel),
        title="Parallel split",
        subtitle="Run independent branches together",
        inputs=[port("in", "flow", Flow)],
        outputs=[port("a", "A", Flow), port("b", "B", Flow)],
        configured=true,
      )
    Custom(name) =>
      CanvasNode::from_parts(
        id~,
        position~,
        size=try! NodeSize::from_wh(width=250.0, height=138.0),
        kind=NodeKind::Workflow(Custom(name)),
        title=name,
        subtitle="Custom workflow step",
        inputs=[port("in", "any", Any)],
        outputs=[port("out", "any", Any)],
        configured=false,
      )
  }
}

///|
pub impl Default for InteractionState with fn default() -> InteractionState {
  { gesture: Idle, selected_nodes: [], }
}

///|
pub fn find_node(nodes : ArrayView[CanvasNode], id : NodeId) -> CanvasNode? {
  for node in nodes {
    if node.id == id {
      return Some(node)
    }
  }
  None
}

///|
pub fn find_position(
  positions : ArrayView[NodePosition],
  id : NodeId,
) -> NodePosition? {
  for pos in positions {
    if pos.id == id {
      return Some(pos)
    }
  }
  None
}

///|
fn edge_exists(
  edges : ArrayView[Edge],
  source : NodeId,
  source_port : String,
  target : NodeId,
  target_port : String,
) -> Bool {
  edges
  .iter()
  .any(fn(e) { edge_matches_ports(e, source, source_port, target, target_port) })
}

///|
fn port_type_compatible(source : PortType, target : PortType) -> Bool {
  source == target || source == Any || target == Any
}

///|
fn port_by_id(ports : ArrayView[PortDef], id : String) -> PortDef? {
  ports.iter().find_first(fn(port) { port.id == id })
}

///|
pub fn port_type_by_id(ports : ArrayView[PortDef], id : String) -> PortType? {
  port_by_id(ports, id).map(fn(port) { port.port_type })
}

///|
fn target_port_has_capacity(
  edges : Array[Edge],
  target : NodeId,
  target_port : String,
  target_def : PortDef,
) -> Bool {
  target_def.allows_fan_in ||
  !edges
  .iter()
  .any(fn(edge) { edge.target == target && edge.target_port == target_port })
}

///|
pub fn can_commit_edge(
  state : CanvasState,
  source : NodeId,
  source_port : String,
  target : NodeId,
  target_port : String,
) -> Bool {
  if source == target ||
    edge_exists(state.document.edges, source, source_port, target, target_port) {
    false
  } else {
    match
      (
        find_node(state.document.nodes, source),
        find_node(state.document.nodes, target),
      ) {
      (Some(source_node), Some(target_node)) =>
        match
          (
            port_by_id(source_node.outputs, source_port),
            port_by_id(target_node.inputs, target_port),
          ) {
          (Some(source_def), Some(target_def)) =>
            port_type_compatible(source_def.port_type, target_def.port_type) &&
            target_port_has_capacity(
              state.document.edges,
              target,
              target_port,
              target_def,
            )
          _ => false
        }
      _ => false
    }
  }
}

///|
fn append_edge(
  state : CanvasState,
  source : NodeId,
  source_port : String,
  target : NodeId,
  target_port : String,
) -> CanvasState {
  let edge = Edge::from_endpoints(source, source_port, target, target_port)
  let edges = state.document.edges.copy()
  edges.push(edge)
  { ..state, document: { ..state.document, edges, }, }
}

///|
fn edge_incident_to_nodes(edge : Edge, nodes : Array[NodeId]) -> Bool {
  nodes.contains(edge.source) || nodes.contains(edge.target)
}

///|
fn edge_matches_ports(
  edge : Edge,
  source : NodeId,
  source_port : String,
  target : NodeId,
  target_port : String,
) -> Bool {
  edge.source == source &&
  edge.source_port == source_port &&
  edge.target == target &&
  edge.target_port == target_port
}

///|
fn disconnect_ports_from_state(
  state : CanvasState,
  source : NodeId,
  source_port : String,
  target : NodeId,
  target_port : String,
) -> CanvasState {
  let edges = state.document.edges.filter(fn(edge) {
    !edge_matches_ports(edge, source, source_port, target, target_port)
  })
  { ..state, document: { ..state.document, edges, }, }
}

///|
fn delete_nodes_from_state(
  state : CanvasState,
  deleted : Array[NodeId],
) -> CanvasState {
  if deleted.length() == 0 {
    return state
  }
  let nodes = state.document.nodes.filter(fn(node) {
    !deleted.contains(node.id)
  })
  let edges = state.document.edges.filter(fn(edge) {
    !edge_incident_to_nodes(edge, deleted)
  })
  let selected_nodes = state.interaction.selected_nodes.filter(fn(node) {
    !deleted.contains(node)
  })
  let interaction : InteractionState = { gesture: Idle, selected_nodes, }
  { ..state, document: { ..state.document, nodes, edges, }, interaction, }
}

///|
fn set_selection(state : CanvasState, nodes : Array[NodeId]) -> CanvasState {
  { ..state, interaction: { ..state.interaction, selected_nodes: nodes, }, }
}

///|
pub fn apply_action(
  state : CanvasState,
  action : WorkflowAction,
) -> CanvasState {
  match action {
    AddNode(node) => {
      let nodes = state.document.nodes.copy()
      nodes.push(node)
      {
        ..state,
        document: {
          ..state.document,
          nodes,
          next_node_id: state.document.next_node_id + 1,
        },
      }
    }
    MoveNodes(positions) => {
      let nodes = state.document.nodes.map(fn(node) {
        match find_position(positions, node.id) {
          None => node
          Some(pos) => node.with_position(pos.point)
        }
      })
      { ..state, document: { ..state.document, nodes, }, }
    }
    ConnectPorts(source, source_port, target, target_port) =>
      if can_commit_edge(state, source, source_port, target, target_port) {
        append_edge(state, source, source_port, target, target_port)
      } else {
        state
      }
    DisconnectPorts(source, source_port, target, target_port) =>
      disconnect_ports_from_state(
        state, source, source_port, target, target_port,
      )
    DeleteNodes(nodes) => delete_nodes_from_state(state, nodes)
    RenameNode(node_id, name) => {
      let nodes = state.document.nodes.map(fn(node) {
        if node.id == node_id {
          { ..node, title: name, }
        } else {
          node
        }
      })
      { ..state, document: { ..state.document, nodes, }, }
    }
    SetNodeParam(_, _, _) => state
    SelectNodes(nodes) => set_selection(state, nodes)
    SetViewport(viewport) => { ..state, viewport, }
  }
}

///|
fn append_history(
  state : CanvasState,
  operation : GraphOperation,
) -> CanvasState {
  let action_log = state.action_log.copy()
  action_log.push(operation)
  { ..state, action_log, }
}

///|
pub fn apply_operation(
  state : CanvasState,
  operation : GraphOperation,
) -> CanvasState {
  append_history(apply_action(state, operation.action()), operation)
}

///|
pub fn record_action(
  state : CanvasState,
  action : WorkflowAction,
) -> CanvasState {
  apply_operation(state, GraphOperation(action))
}

///|
pub fn replay_operations(
  initial : CanvasState,
  operations : ArrayView[GraphOperation],
) -> CanvasState {
  let mut state = initial
  for operation in operations {
    state = apply_operation(state, operation)
  }
  state
}

///|
/// Default state centers the world origin in a 1440×800 browser viewport
/// and seeds a typed workflow that exercises sequence, transformation, branch,
/// loop, and parallel-flow concepts.
pub impl Default for CanvasState with fn default() -> CanvasState {
  let nodes = [
    make_workflow_node(
      NodeId("1"),
      TimerTrigger,
      try! WorldPoint::from_xy(x=-520.0, y=-190.0),
    ),
    make_workflow_node(
      NodeId("2"),
      HttpRequest,
      try! WorldPoint::from_xy(x=-190.0, y=-190.0),
    ),
    make_workflow_node(
      NodeId("3"),
      DataFormatter,
      try! WorldPoint::from_xy(x=155.0, y=-190.0),
    ),
    make_workflow_node(
      NodeId("4"),
      ConditionalBranch,
      try! WorldPoint::from_xy(x=500.0, y=-190.0),
    ),
    make_workflow_node(
      NodeId("5"),
      Loop,
      try! WorldPoint::from_xy(x=150.0, y=60.0),
    ),
    make_workflow_node(
      NodeId("6"),
      Parallel,
      try! WorldPoint::from_xy(x=500.0, y=70.0),
    ),
  ]
  {
    viewport: default_viewport(),
    document: {
      nodes,
      edges: [
        Edge::from_endpoints(NodeId("1"), "tick", NodeId("2"), "in"),
        Edge::from_endpoints(NodeId("2"), "json", NodeId("3"), "json"),
        Edge::from_endpoints(NodeId("3"), "text", NodeId("4"), "text"),
      ],
      next_node_id: 7,
    },
    interaction: Default::default(),
    action_log: [],
  }
}
