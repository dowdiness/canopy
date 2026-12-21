///|
/// Source-backed Graph DSL host policy stays in this example adapter: viewport
/// defaults, diagnostics, Graph DSL node templates, and render-param enrichment
/// live here while pointer/drag/zoom mechanics continue to reuse
/// `@graph_model` reducers.
fn default_source_graph_viewport() -> Viewport {
  Viewport::from_scale(
    origin=try! ScreenPoint::from_xy(x=360.0, y=330.0),
    scale=try! @spatial.Scale::from_double(value=1.0),
  )
}

///|
struct SourceNodePosition {
  binding : String
  position : WorldPoint
}

///|
/// Whether the live graph's parser still follows the source.
priv enum ParserState {
  /// The parser holds this text: what `live` was last brought to. The
  /// session's `source` can run ahead of it, because the editor's text is
  /// saved before a fallible parser publication.
  Live(String)
  /// The parser stopped for good with this Failure; nothing it holds is
  /// trusted, and every later mutation is refused.
  Stopped(Failure)
}

///|
struct SourceBackedGraph {
  source_id : @diagnostic.SourceId
  live : @graph_dsl.LiveGraph
  mut parser : ParserState
  mut listeners : Array[SourceGraphListener]
  mut next_listener_id : Int32
  /// Ordered source transitions; the continuity witness for reviewed edits.
  journal : SourceJournal
  /// Session-owned review state for reviewed numeric edits.
  review : ReviewSession
  mut source : String
  mut viewport : Viewport
  mut interaction : InteractionState
  mut selected_edge : EdgeId?
  mut drag_preview : DragPreview
  mut layout : Array[SourceNodePosition]
  mut action_log : Array[GraphOperation]
}

///|
fn source_graph_source_id(handle : Int32) -> @diagnostic.SourceId {
  @diagnostic.SourceId("canopy-canvas-source-graph:" + handle.to_string())
}

///|
fn SourceBackedGraph::SourceBackedGraph(
  source_id : @diagnostic.SourceId,
  source : String,
) -> SourceBackedGraph {
  {
    source_id,
    live: @graph_dsl.LiveGraph(source, source_id~),
    parser: Live(source),
    listeners: [],
    next_listener_id: 0,
    journal: SourceJournal::new(),
    review: ReviewSession::new(),
    source,
    viewport: default_source_graph_viewport(),
    interaction: Default::default(),
    selected_edge: None,
    drag_preview: Default::default(),
    layout: [],
    action_log: [],
  }
}

///|
fn SourceBackedGraph::dispose(self : SourceBackedGraph) -> Unit {
  // Drop listeners first so a post-dispose notification can never fire.
  self.listeners = []
}

///|
priv struct SourceGraphListener {
  id : Int32
  callback : () -> Unit
}

///|
/// Handle returned by `SourceBackedGraph::subscribe`. `unsubscribe` detaches
/// the listener; it is idempotent and safe after the graph is disposed.
struct SourceGraphSubscription {
  graph : SourceBackedGraph
  id : Int32
}

///|
fn SourceGraphSubscription::unsubscribe(self : SourceGraphSubscription) -> Unit {
  self.graph.listeners = self.graph.listeners.filter(listener => {
    listener.id != self.id
  })
}

///|
/// Subscribe to settle notifications. `listener` runs, with no payload, after
/// every live-graph update (edit or reset, whatever the projection outcome), so
/// consumers pull the current value on the ping and dedupe themselves. It runs
/// synchronously inside the mutation and must not mutate this graph.
fn SourceBackedGraph::subscribe(
  self : SourceBackedGraph,
  listener : () -> Unit,
) -> SourceGraphSubscription {
  let id = self.next_listener_id
  self.next_listener_id = id + 1
  self.listeners.push({ id, callback: listener, })
  { graph: self, id, }
}

///|
/// Notify listeners from a snapshot so a listener may detach itself.
fn SourceBackedGraph::notify_listeners(self : SourceBackedGraph) -> Unit {
  for listener in self.listeners.copy() {
    (listener.callback)()
  }
}

///|
/// Messages explaining why the live graph rejected its latest source.
fn graph_rejection_messages(
  reason : @graph_dsl.GraphRejection,
) -> Array[String] {
  match reason {
    Parser(diagnostics) => diagnostics.format()
    Projection(messages) => messages.iter().collect()
  }
}

///|
/// The graph projected from the live source, or why it is not graph-valid.
fn SourceBackedGraph::current_result(
  self : SourceBackedGraph,
) -> Result[@graph_dsl.GraphDoc, String] {
  match self.live.state() {
    Current(doc) => Ok(doc)
    Rejected(reason~, ..) => Err(graph_rejection_messages(reason).join("; "))
  }
}

///|
/// The most recently accepted graph, for display while the source is invalid.
/// It never authorizes a write.
fn SourceBackedGraph::last_good(
  self : SourceBackedGraph,
) -> @graph_dsl.GraphDoc? {
  match self.live.state() {
    Current(doc) => Some(doc)
    Rejected(last_good~, ..) => last_good
  }
}

///|
fn SourceBackedGraph::diagnostics(self : SourceBackedGraph) -> Array[String] {
  match self.live.state() {
    Current(_) => []
    Rejected(reason~, ..) => graph_rejection_messages(reason)
  }
}

///|
/// The text the live parser holds; re-raises the original parser Failure once
/// the parser has stopped.
fn SourceBackedGraph::live_source(
  self : SourceBackedGraph,
) -> String raise Failure {
  match self.parser {
    Live(source) => source
    Stopped(failure) => raise failure
  }
}

///|
/// Re-raise the original parser Failure once the parser has stopped.
fn SourceBackedGraph::raise_if_stopped(
  self : SourceBackedGraph,
) -> Unit raise Failure {
  ignore(self.live_source())
}

///|
fn SourceBackedGraph::is_stopped(self : SourceBackedGraph) -> Bool {
  self.parser is Stopped(_)
}

///|
/// Stop the parser for good and raise its Failure. Canvas treats a change the
/// live graph cannot apply to the text it holds as adapter divergence: there is
/// no safe recovery short of a reload, so every later mutation is refused.
fn[T] SourceBackedGraph::stop_parser(
  self : SourceBackedGraph,
  detail : String,
) -> T raise Failure {
  let failure = Failure::Failure("graph parser stopped: " + detail)
  self.parser = Stopped(failure)
  raise failure
}

///|
/// Apply one positional change set — a lowered graph operation or one batch
/// the source editor delivered — to the attachment and record it in the
/// session journal. A stopped parser refuses before anything is recorded;
/// otherwise the entry is recorded before publication, because the source
/// text is canonical even if parser publication fails.
fn SourceBackedGraph::attachment_apply_changes(
  self : SourceBackedGraph,
  changes : @text_change.ChangeSet,
  new_source : String,
) -> Unit raise Failure {
  let live_source = self.live_source()
  self.journal.record(Edited(changes))
  let applied = changes.apply(live_source) catch {
    error => self.stop_parser("changes do not fit the live source: \{error}")
  }
  guard applied == new_source else {
    self.stop_parser("changes do not produce the expected source")
  }
  self.live.apply_changes(changes) catch {
    @loom.SourceMismatch => self.stop_parser("live source diverged")
  }
  self.parser = Live(new_source)
  self.observe_settled_identity()
  self.notify_listeners()
}

///|
/// Record which bindings own which binding spans when the live source is
/// graph-valid. An invalid source binds nothing, so it records nothing.
///
/// Only sessions that have captured a binding witness pay for this: every
/// witness is captured after tracking starts, so no witness can need evidence
/// from an unobserved state.
fn SourceBackedGraph::observe_settled_identity(
  self : SourceBackedGraph,
) -> Unit {
  guard self.review.tracking_bindings else { return }
  match self.current_result() {
    Ok(doc) =>
      self.journal.observe_settled(
        doc
        .nodes()
        .iter()
        .map(node => (node.binding(), binding_span_of(node)))
        .collect(),
      )
    Err(_) => ()
  }
}

///|
/// Replace the attachment source as a whole. No positional lineage survives a
/// reset, even when the text is unchanged.
fn SourceBackedGraph::attachment_reset(
  self : SourceBackedGraph,
  new_source : String,
) -> Unit raise Failure {
  self.raise_if_stopped()
  self.journal.record(Reset)
  self.live.replace_source(new_source)
  self.parser = Live(new_source)
  self.observe_settled_identity()
  self.notify_listeners()
}

///|
fn source_graph_by_handle(handle : Int32) -> SourceBackedGraph? {
  match canvas_backing(handle) {
    Some(Source(graph)) => Some(graph)
    _ => None
  }
}

///|
fn empty_source_canvas_state() -> CanvasState {
  {
    viewport: default_source_graph_viewport(),
    document: { nodes: [], edges: [], next_node_id: 1, },
    interaction: Default::default(),
    action_log: [],
  }
}

///|
fn graph_input_reference(param : @graph_dsl.GraphParam) -> String? {
  for token in param.value_tokens() {
    if token.role() == @graph_dsl.InputReference {
      return Some(token.text())
    }
  }
  None
}

///|
fn canvas_id_for_binding(
  doc : @graph_dsl.GraphDoc,
  binding : String,
) -> NodeId? {
  match doc.find_node(binding) {
    Some(node) => Some(NodeId(node.id()))
    None => None
  }
}

///|
fn graph_node_for_canvas_id(
  doc : @graph_dsl.GraphDoc,
  id : NodeId,
) -> @graph_dsl.GraphNode? {
  doc.find_node_by_id(id.to_string())
}

///|
fn graph_param_value_kind_text(kind : @graph_dsl.GraphValueKind) -> String {
  match kind {
    @graph_dsl.Numeric => "numeric"
    @graph_dsl.StringValue => "string"
    @graph_dsl.EnumValue => "enum"
    @graph_dsl.InputRef => "input-ref"
  }
}

///|
fn graph_param_token_text(
  param : @graph_dsl.GraphParam,
  role : @graph_dsl.GraphTokenRole,
) -> String? {
  let tokens = param.value_tokens()
  match tokens.search_by(fn(token) { token.role() == role }) {
    Some(index) => Some(tokens[index].text())
    None => None
  }
}

///|
fn graph_param_value_text(param : @graph_dsl.GraphParam) -> String {
  let role = match param.value_kind() {
    @graph_dsl.Numeric => @graph_dsl.NumericParameter
    @graph_dsl.StringValue => @graph_dsl.StringField
    @graph_dsl.EnumValue => @graph_dsl.EnumField
    @graph_dsl.InputRef => @graph_dsl.InputReference
  }
  match graph_param_token_text(param, role) {
    Some(text) => text
    None => ""
  }
}

///|
fn graph_param_json(param : @graph_dsl.GraphParam) -> NodeParamJson {
  let value_kind = param.value_kind()
  {
    name: param.name(),
    value_kind: graph_param_value_kind_text(value_kind),
    value: graph_param_value_text(param),
    unit: graph_param_token_text(param, @graph_dsl.Unit),
    editable: match value_kind {
      @graph_dsl.Numeric => true
      _ => false
    },
  }
}

///|
fn source_node_to_json(
  node_index : Map[String, @graph_dsl.GraphNode],
  node : CanvasNode,
) -> NodeJson {
  let base = node_to_json(node)
  match node_index.get(node.id.to_string()) {
    Some(graph_node) =>
      {
        ..base,
        params: graph_node.params().iter().map(graph_param_json).collect(),
      }
    None => base
  }
}

///|
fn canvas_node_from_graph_node(
  index : Int32,
  graph_node : @graph_dsl.GraphNode,
) -> CanvasNode {
  @graph_model.CanvasNode::from_parts(
    id=NodeId(graph_node.id()),
    position=try! @spatial.WorldPoint::from_xy(
      x=index.to_double() * 300.0,
      y=0.0,
    ),
    size=try! @graph_model.NodeSize::from_wh(width=250.0, height=138.0),
    kind=Workflow(Custom(graph_node.constructor_name())),
    title=graph_node.binding(),
    subtitle=graph_node.constructor_name(),
    inputs=[@graph_model.port("input", "input", Any)],
    outputs=[@graph_model.port("out", "out", Any)],
    configured=true,
  )
}

///|
fn source_layout_for_binding(
  layout : Array[SourceNodePosition],
  binding : String,
) -> SourceNodePosition? {
  for position in layout {
    if position.binding == binding {
      return Some(position)
    }
  }
  None
}

///|
fn canvas_node_with_source_layout(
  node : CanvasNode,
  layout : Array[SourceNodePosition],
) -> CanvasNode {
  match source_layout_for_binding(layout, node.title) {
    Some(position) => node.with_position(position.position)
    None => node
  }
}

///|
fn canvas_state_with_source_layout(
  state : CanvasState,
  layout : Array[SourceNodePosition],
) -> CanvasState {
  let nodes : Array[CanvasNode] = []
  for node in state.document.nodes {
    nodes.push(canvas_node_with_source_layout(node, layout))
  }
  { ..state, document: { ..state.document, nodes, }, }
}

///|
fn canvas_from_graph_doc(doc : @graph_dsl.GraphDoc) -> CanvasState {
  let nodes : Array[CanvasNode] = []
  for i, graph_node in doc.nodes() {
    nodes.push(canvas_node_from_graph_node(i, graph_node))
  }
  let edges : Array[Edge] = []
  for graph_node in doc.nodes() {
    let target = NodeId(graph_node.id())
    for param in graph_node.params() {
      match graph_input_reference(param) {
        None => ()
        Some(source_binding) =>
          match canvas_id_for_binding(doc, source_binding) {
            None => ()
            Some(source) =>
              edges.push({
                id: EdgeId::from_edge(source, "out", target, param.name()),
                source,
                source_port: "out",
                target,
                target_port: param.name(),
              })
          }
      }
    }
  }
  {
    viewport: Viewport::from_scale(
      origin=try! ScreenPoint::from_xy(x=0.0, y=0.0),
      scale=try! @spatial.Scale::from_double(value=1.0),
    ),
    document: { nodes, edges, next_node_id: nodes.length() + 1, },
    interaction: Default::default(),
    action_log: [],
  }
}

///|
fn source_graph_doc_for_render(
  graph : SourceBackedGraph,
) -> @graph_dsl.GraphDoc? {
  graph.last_good()
}

///|
fn SourceBackedGraph::state_for_doc(
  self : SourceBackedGraph,
  doc : @graph_dsl.GraphDoc,
) -> CanvasState {
  let state = canvas_state_with_source_layout(
    canvas_from_graph_doc(doc),
    self.layout,
  )
  {
    ..state,
    viewport: self.viewport,
    interaction: self.interaction,
    action_log: self.action_log.copy(),
  }
}

///|
fn source_graph_base_canvas_state(graph : SourceBackedGraph) -> CanvasState {
  match source_graph_doc_for_render(graph) {
    Some(doc) => graph.state_for_doc(doc)
    None => { ..empty_source_canvas_state(), viewport: graph.viewport, }
  }
}

///|
fn source_graph_canvas_state(graph : SourceBackedGraph) -> CanvasState {
  let state = source_graph_base_canvas_state(graph)
  match graph.interaction.gesture {
    Dragging(_, did_move=true) =>
      @graph_model.state_with_preview_nodes(state, graph.drag_preview)
    _ => state
  }
}

///|
fn source_graph_validation(graph : SourceBackedGraph) -> Array[ValidationJson] {
  let messages : Array[ValidationJson] = []
  for message in graph.diagnostics() {
    messages.push({ severity: "error", message, node_id: None, })
  }
  messages
}

///|
#derive(ToJson, FromJson)
struct SourceGraphOperationResultJson {
  applied : Bool
  source : String
  diagnostics : Array[String]
  action_count : Int32
  message : String?
}

///|
fn source_graph_operation_result_json(
  applied : Bool,
  source : String,
  diagnostics : Array[String],
  action_count : Int32,
  message : String?,
) -> SourceGraphOperationResultJson {
  { applied, source, diagnostics, action_count, message, }
}

///|
fn source_graph_operation_result(
  applied : Bool,
  source : String,
  diagnostics : Array[String],
  action_count : Int32,
  message : String?,
) -> String {
  ToJson::to_json(
    source_graph_operation_result_json(
      applied, source, diagnostics, action_count, message,
    ),
  ).stringify()
}

///|
fn source_graph_result_json_for_graph(
  graph : SourceBackedGraph,
  applied : Bool,
  message : String?,
) -> SourceGraphOperationResultJson {
  source_graph_operation_result_json(
    applied,
    graph.source,
    graph.diagnostics(),
    graph.action_log.length(),
    message,
  )
}

///|
fn source_graph_result_for_graph(
  graph : SourceBackedGraph,
  applied : Bool,
  message : String?,
) -> String {
  ToJson::to_json(source_graph_result_json_for_graph(graph, applied, message)).stringify()
}

///|
fn decode_graph_operation(json_text : String) -> Result[GraphOperation, String] {
  let json = @json.parse(json_text) catch {
    _ => return Err("operation JSON parse failed")
  }
  let operation : GraphOperation = @json.from_json(json) catch {
    _ => return Err("operation JSON decode failed")
  }
  Ok(operation)
}

///|
fn source_graph_current_doc(
  graph : SourceBackedGraph,
) -> Result[@graph_dsl.GraphDoc, String] {
  match graph.current_result() {
    Ok(doc) => Ok(doc)
    Err(message) => Err("current source is not graph-valid: " + message)
  }
}

///|
fn lower_rename_node(
  doc : @graph_dsl.GraphDoc,
  node_id : NodeId,
  new_name : String,
) -> Result[SourceOperationEdit, String] {
  let node = match graph_node_for_canvas_id(doc, node_id) {
    Some(node) => node
    None => return Err("cannot lower RenameNode: missing node")
  }
  match doc.rename_node(from=node.binding(), to=new_name) {
    Some(edit) => Ok(ExactLoweredEdit(edit))
    None =>
      Err(
        "cannot lower RenameNode for binding '" +
        node.binding() +
        "' to '" +
        new_name +
        "'",
      )
  }
}

///|
fn lower_set_node_param(
  doc : @graph_dsl.GraphDoc,
  node_id : NodeId,
  parameter : String,
  value : String,
) -> Result[SourceOperationEdit, String] {
  let node = match graph_node_for_canvas_id(doc, node_id) {
    Some(node) => node
    None => return Err("cannot lower SetNodeParam: missing node")
  }
  match doc.set_number(node=node.binding(), param=parameter, value~) {
    Some(edit) => Ok(ExactLoweredEdit(edit))
    None =>
      Err(
        "cannot lower SetNodeParam for binding '" +
        node.binding() +
        "' parameter '" +
        parameter +
        "'",
      )
  }
}

///|
fn lower_source_operation(
  doc : @graph_dsl.GraphDoc,
  operation : GraphOperation,
) -> Result[SourceOperationEdit, String] {
  match operation.action() {
    AddNode(node) =>
      match doc.add_node(name=node.title, kind=node.subtitle) {
        Some(edit) => Ok(ExactLoweredEdit(edit))
        None =>
          Err(
            "cannot lower AddNode for binding '" +
            node.title +
            "' and constructor '" +
            node.subtitle +
            "'",
          )
      }
    ConnectPorts(source, source_port, target, target_port) => {
      if source_port != "out" {
        return Err("graph-dsl source connections must use port 'out'")
      }
      if target_port != "input" {
        return Err("graph-dsl target connections must use port 'input'")
      }
      let source_node = match graph_node_for_canvas_id(doc, source) {
        Some(node) => node
        None => return Err("cannot lower ConnectPorts: missing source node")
      }
      let target_node = match graph_node_for_canvas_id(doc, target) {
        Some(node) => node
        None => return Err("cannot lower ConnectPorts: missing target node")
      }
      match
        doc.add_connection(
          target=target_node.binding(),
          source=source_node.binding(),
        ) {
        Some(edit) => Ok(ExactLoweredEdit(edit))
        None => Err("cannot lower ConnectPorts into source")
      }
    }
    DeleteNodes(nodes) => lower_delete_nodes(doc, nodes)
    RenameNode(node_id, new_name) => lower_rename_node(doc, node_id, new_name)
    SetNodeParam(node_id, parameter, value) =>
      lower_set_node_param(doc, node_id, parameter, value)
    DisconnectPorts(source, source_port, target, target_port) =>
      lower_disconnect_ports(doc, source, source_port, target, target_port)
    MoveNodes(_) =>
      Err("MoveNodes is local layout state; source lowering is not defined")
    SelectNodes(_) =>
      Err(
        "SelectNodes is local selection state; source lowering is not defined",
      )
    SetViewport(_) =>
      Err("SetViewport is local viewport state; source lowering is not defined")
  }
}

///|
fn SourceBackedGraph::apply_source_edit(
  self : SourceBackedGraph,
  edit : SourceOperationEdit,
) -> Result[@graph_dsl.GraphDoc, String] raise Failure {
  // A stopped parser refuses before canonical source changes.
  self.raise_if_stopped()
  let old_source = self.source
  let new_source = match edit {
    ExactLoweredEdit(edit) => edit.new_source()
    WholeSourceReplacement(new_source) => new_source
  }
  // Source is canonical even if parser publication fails after acceptance.
  self.source = new_source
  match edit {
    // A lowered edit keeps positional lineage, however many ranges it
    // replaces; ranges it does not touch survive it.
    ExactLoweredEdit(edit) =>
      self.attachment_apply_changes(edit.change_set(), new_source)
    WholeSourceReplacement(_) => self.attachment_reset(new_source)
  }
  match self.current_result() {
    Ok(doc) => Ok(doc)
    Err(message) => {
      self.source = old_source
      self.attachment_reset(old_source)
      Err(message)
    }
  }
}

///|
/// Apply one batch of CodeMirror changes to the source-backed graph as one
/// change set.
///
/// CodeMirror reports every replaced range of a delivered batch in the
/// coordinates of the document before that batch, which is exactly a
/// `ChangeSet` over `self.source`; the attachment reparses it once and the
/// journal records it as one transition. Only the state after the whole batch
/// is observed.
///
/// The editor is the source of truth for text: `self.source` always tracks the
/// editor's buffer (`expected_doc`, the editor's authoritative post-batch
/// text), and the rendered graph is derived — `current_result()` when valid,
/// else `last_good()` (see `source_graph_doc_for_render`). We therefore do NOT
/// roll back when a batch leaves the source not graph-valid: the attachment
/// keeps the invalid source and its identity tracker realigns node identity
/// across failed parses, so the next valid keystroke recovers incrementally
/// with stable identity (no whole-source churn).
fn SourceBackedGraph::apply_codemirror_changes(
  self : SourceBackedGraph,
  changes : Array[@codemirror.ChangeDelta],
  expected_doc : String,
) -> SourceGraphOperationResultJson raise Failure {
  self.raise_if_stopped()
  let old_source = self.source
  // The editor is canonical. Save its authoritative text before a fallible
  // parser publication so a terminal Failure cannot leave stale/partial text.
  self.source = expected_doc
  match codemirror_change_set(old_source, changes, expected_doc) {
    Some(change_set) => self.attachment_apply_changes(change_set, expected_doc)
    // Stale-editor guard: the batch does not take the adapter's text to the
    // editor's, so the adapter had diverged from the editor. Reparse the
    // editor's text so the keystroke wins.
    None => self.attachment_reset(expected_doc)
  }
  match source_graph_current_doc(self) {
    Ok(doc) => {
      // Identity is the tracker token, stable across delta reparse — selection
      // survives with no remap; only drop tokens that no longer exist.
      self.prune_selection_to_doc(doc)
      source_graph_result_json_for_graph(self, true, None)
    }
    Err(message) =>
      source_graph_result_json_for_graph(self, false, Some(message))
  }
}

///|
/// Handle-addressed entry point for applying a CodeMirror change batch to a
/// registered source-backed graph. The source CodeMirror editor's
/// `listen(on_change=...)` subscription forwards its `ChangeDelta` batch here.
fn apply_source_graph_codemirror_changes(
  handle : Int32,
  changes : Array[@codemirror.ChangeDelta],
  expected_doc : String,
) -> SourceGraphOperationResultJson raise Failure {
  match source_graph_by_handle(handle) {
    Some(graph) => graph.apply_codemirror_changes(changes, expected_doc)
    None =>
      source_graph_operation_result_json(
        false,
        "",
        ["source graph handle not found"],
        0,
        Some("source graph handle not found"),
      )
  }
}

///|
fn realized_source_operation(
  doc : @graph_dsl.GraphDoc,
  operation : GraphOperation,
) -> GraphOperation {
  match operation.action() {
    AddNode(node) =>
      match canvas_id_for_binding(doc, node.title) {
        Some(id) =>
          GraphOperation(
            AddNode(
              @graph_model.CanvasNode::from_parts(
                id~,
                position=node.position(),
                size=node.size(),
                kind=node.kind,
                title=node.title,
                subtitle=node.subtitle,
                inputs=node.inputs,
                outputs=node.outputs,
                configured=node.configured,
              ),
            ),
          )
        None => operation
      }
    _ => operation
  }
}

///|
fn SourceBackedGraph::append_operation(
  self : SourceBackedGraph,
  operation : GraphOperation,
) -> Unit {
  self.action_log.push(operation)
}

///|
/// Drop any selected node whose tracker token no longer exists in `doc`, and
/// reset in-flight gesture state. Identity is the token (`NodeId`), stable
/// across delta reparse, so survivors keep their selection with no remapping;
/// deleted or atomically-churned tokens fall out naturally.
fn SourceBackedGraph::prune_selection_to_doc(
  self : SourceBackedGraph,
  doc : @graph_dsl.GraphDoc,
) -> Unit {
  let selected_nodes = self.interaction.selected_nodes.filter(fn(id) {
    doc.find_node_by_id(id.to_string()) is Some(_)
  })
  self.reconcile_selected_edge_from_state(
    canvas_state_with_source_layout(canvas_from_graph_doc(doc), self.layout),
  )
  self.drag_preview = Default::default()
  self.interaction = { gesture: Idle, selected_nodes, }
}

///|
/// Clear an edge selection whose stable endpoint identity no longer exists in
/// the current source-backed graph snapshot.
fn SourceBackedGraph::reconcile_selected_edge_from_state(
  self : SourceBackedGraph,
  state : CanvasState,
) -> Unit {
  match self.selected_edge {
    None => ()
    Some(id) =>
      if state.document.edges.search_by(fn(edge) { edge.id == id }) is None {
        self.selected_edge = None
      }
  }
}

///|
fn SourceBackedGraph::select_edge(
  self : SourceBackedGraph,
  edge : EdgeId,
) -> Unit {
  let state = source_graph_base_canvas_state(self)
  if state.document.edges.search_by(fn(candidate) { candidate.id == edge })
    is Some(_) {
    self.selected_edge = Some(edge)
  } else {
    self.selected_edge = None
  }
}

///|
fn SourceBackedGraph::clear_selected_edge(self : SourceBackedGraph) -> Unit {
  self.selected_edge = None
}

///|
/// Disconnect one captured edge target through canonical source lowering.
fn SourceBackedGraph::disconnect_edge(
  self : SourceBackedGraph,
  edge_id : EdgeId,
) -> SourceGraphOperationResultJson raise Failure {
  let state = source_graph_base_canvas_state(self)
  match state.document.edges.search_by(fn(edge) { edge.id == edge_id }) {
    Some(index) => {
      let edge = state.document.edges[index]
      // Preserve the existing context-disconnect contract: selection is
      // ephemeral and clears even when source lowering is rejected.
      self.clear_selected_edge()
      let result = self.apply_operation(
        GraphOperation(
          DisconnectPorts(
            edge.source,
            edge.source_port,
            edge.target,
            edge.target_port,
          ),
        ),
      )
      {
        ..result,
        message: if result.applied {
          Some("Disconnected selected edge through graph-dsl source.")
        } else {
          result.message
        },
      }
    }
    None => {
      self.clear_selected_edge()
      source_graph_result_json_for_graph(self, false, None)
    }
  }
}

///|
fn SourceBackedGraph::rename_selection_token(
  self : SourceBackedGraph,
  old : NodeId,
  new : NodeId,
) -> Unit {
  let selected_nodes = self.interaction.selected_nodes.map(fn(id) {
    if id == old {
      new
    } else {
      id
    }
  })
  self.interaction = { ..self.interaction, selected_nodes, }
}

///|
fn SourceBackedGraph::rename_layout_binding(
  self : SourceBackedGraph,
  old_binding : String,
  new_binding : String,
) -> Unit {
  self.layout = self.layout.map(fn(position) {
    if position.binding == old_binding {
      { ..position, binding: new_binding, }
    } else {
      position
    }
  })
}

///|
fn SourceBackedGraph::sync_local_operation_state(
  self : SourceBackedGraph,
  old_doc : @graph_dsl.GraphDoc,
  new_doc : @graph_dsl.GraphDoc,
  operation : GraphOperation,
) -> Unit {
  match operation.action() {
    DeleteNodes(_) => {
      self.prune_selection_to_doc(new_doc)
      self.sync_layout_from_state(source_graph_base_canvas_state(self))
    }
    RenameNode(node_id, new_binding) =>
      match graph_node_for_canvas_id(old_doc, node_id) {
        Some(node) => {
          self.rename_layout_binding(node.binding(), new_binding)
          // The token embeds the binding, so the renamed node's id changes;
          // carry any live selection of it forward to the new token.
          match new_doc.find_node(new_binding) {
            Some(renamed) =>
              self.rename_selection_token(node_id, NodeId(renamed.id()))
            None => ()
          }
        }
        None => ()
      }
    _ => ()
  }
  self.reconcile_selected_edge_from_state(
    canvas_state_with_source_layout(canvas_from_graph_doc(new_doc), self.layout),
  )
}

///|
fn SourceBackedGraph::sync_layout_from_state(
  self : SourceBackedGraph,
  state : CanvasState,
) -> Unit {
  let layout : Array[SourceNodePosition] = []
  for node in state.document.nodes {
    layout.push({ binding: node.title, position: node.position(), })
  }
  self.layout = layout
}

///|
fn SourceBackedGraph::pointer_down_handle(
  self : SourceBackedGraph,
  node_id : NodeId,
  port_id : String,
  sx : Double,
  sy : Double,
) -> Bool {
  let screen = ScreenPoint::from_xy(x=sx, y=sy) catch {
    @spatial.CoordinateError::NonFinite => return false
  }
  let state = source_graph_base_canvas_state(self)
  let world = state.viewport.screen_to_world(screen) catch {
    @spatial.CoordinateError::NonFinite => return false
  }
  let next = @graph_model.update_connect_start(state, node_id, port_id, world)
  if next.interaction != state.interaction {
    self.interaction = next.interaction
    true
  } else {
    false
  }
}

///|
fn SourceBackedGraph::pointer_down(
  self : SourceBackedGraph,
  node_id : String,
  sx : Double,
  sy : Double,
) -> Bool {
  let target : NodeId? = if node_id == "" {
    None
  } else {
    Some(NodeId(node_id))
  }
  let screen = ScreenPoint::from_xy(x=sx, y=sy) catch {
    @spatial.CoordinateError::NonFinite => return false
  }
  let before = source_graph_base_canvas_state(self)
  let state = @graph_model.update_pointer_down(before, target, screen) catch {
    @spatial.CoordinateError::NonFinite => return false
  }
  if state.interaction != before.interaction {
    self.drag_preview = Default::default()
    self.interaction = state.interaction
    true
  } else {
    false
  }
}

///|
fn SourceBackedGraph::pointer_move(
  self : SourceBackedGraph,
  sx : Double,
  sy : Double,
) -> Unit {
  let screen = ScreenPoint::from_xy(x=sx, y=sy) catch {
    @spatial.CoordinateError::NonFinite => return
  }
  let state = source_graph_base_canvas_state(self)
  match state.interaction.gesture {
    Connecting(_, ..) => {
      let world = state.viewport.screen_to_world(screen) catch {
        @spatial.CoordinateError::NonFinite => return
      }
      let next = @graph_model.update_connect_move(state, world)
      if next.interaction != state.interaction {
        self.interaction = next.interaction
      }
    }
    Dragging(drag, ..) => {
      let world = state.viewport.screen_to_world(screen) catch {
        @spatial.CoordinateError::NonFinite => return
      }
      try {
        let preview = @graph_model.drag_preview_from_move(drag, world)
        self.drag_preview = preview
        self.interaction = {
          ..state.interaction,
          gesture: Dragging(drag, did_move=true),
        }
      } catch {
        @spatial.CoordinateError::NonFinite => ()
      }
    }
    Panning(_, ..) => {
      let next = @graph_model.update_pan_move(state, screen)
      if next.viewport != state.viewport ||
        next.interaction != state.interaction {
        self.viewport = next.viewport
        self.interaction = next.interaction
      }
    }
    Idle => ()
  }
}

///|
fn SourceBackedGraph::pointer_up(
  self : SourceBackedGraph,
  node_id : String,
  target_port_id : String,
  additive : Bool,
) -> Unit {
  let state = source_graph_base_canvas_state(self)
  let commit_state = match state.interaction.gesture {
    Dragging(_, did_move=true) =>
      @graph_model.state_with_preview_nodes(state, self.drag_preview)
    _ => state
  }
  let target_node = if node_id == "" { None } else { Some(NodeId(node_id)) }
  let target_port = if target_port_id == "" {
    None
  } else {
    Some(target_port_id)
  }
  let next = @graph_model.update_pointer_up(
    commit_state, target_node, target_port, additive,
  )
  self.sync_layout_from_state(next)
  self.viewport = next.viewport
  self.drag_preview = Default::default()
  self.interaction = next.interaction
  self.action_log = next.action_log.copy()
}

///|
fn SourceBackedGraph::pointer_interrupt(self : SourceBackedGraph) -> Unit {
  let next = @graph_model.update_pointer_interrupt(
    source_graph_base_canvas_state(self),
  )
  self.viewport = next.viewport
  self.drag_preview = Default::default()
  self.interaction = next.interaction
  self.action_log = next.action_log.copy()
}

///|
fn SourceBackedGraph::complete_connection(
  self : SourceBackedGraph,
  source_node_id : NodeId,
  source_port_id : String,
  target : (NodeId, String)?,
) -> Unit {
  let state = source_graph_base_canvas_state(self)
  let operation = match target {
    Some((target_node_id, target_port_id)) =>
      if @graph_model.can_commit_edge(
          state, source_node_id, source_port_id, target_node_id, target_port_id,
        ) {
        Some(
          GraphOperation(
            ConnectPorts(
              source_node_id, source_port_id, target_node_id, target_port_id,
            ),
          ),
        )
      } else {
        None
      }
    None => None
  }
  self.pointer_interrupt()
  match operation {
    Some(operation) =>
      ignore(self.apply_operation(operation)) catch {
        Failure::Failure(_) => ()
      }
    None => ()
  }
}

///|
fn SourceBackedGraph::zoom(
  self : SourceBackedGraph,
  delta_y : Double,
  delta_mode : Int32,
  ctrl_key : Bool,
  cx : Double,
  cy : Double,
  is_mac_like~ : Bool,
) -> Unit {
  let before = source_graph_base_canvas_state(self)
  guard !before.interaction.gesture.is_active() else { return }
  let screen = ScreenPoint::from_xy(x=cx, y=cy) catch {
    @spatial.CoordinateError::NonFinite => return
  }
  let absolute_scale = match
    canvas_wheel_target_scale(
      before.viewport.scale(),
      delta_y,
      delta_mode,
      ctrl_key,
      is_mac_like,
      min_scale=CANVAS_MIN_SCALE,
      max_scale=CANVAS_MAX_SCALE,
    ) {
    Some(scale) => scale
    None => return
  }
  let next = @graph_model.update_viewport_scale_around(
    before, absolute_scale, screen,
  )
  if next.viewport != before.viewport || next.action_log != before.action_log {
    self.viewport = next.viewport
    self.action_log = next.action_log.copy()
  }
}

///|
fn source_graph_node_payload(
  binding : String,
  constructor_name : String,
) -> CanvasNode {
  @graph_model.CanvasNode::from_parts(
    id=NodeId(""),
    position=try! @spatial.WorldPoint::from_xy(x=0.0, y=0.0),
    size=try! @graph_model.NodeSize::from_wh(width=250.0, height=138.0),
    kind=Workflow(Custom(constructor_name)),
    title=binding,
    subtitle=constructor_name,
    inputs=[],
    outputs=[],
    configured=true,
  )
}

///|
fn next_source_binding(doc : @graph_dsl.GraphDoc, base : String) -> String {
  if doc.find_node(base) is None {
    return base
  }
  for suffix = 2 {
    let candidate = base + suffix.to_string()
    if doc.find_node(candidate) is None {
      break candidate
    }
    continue suffix + 1
  }
}

///|
/// Build and apply a unique source insertion after the caller has resolved the
/// live graph. Keeping this receiver-based avoids looking up the handle twice.
fn SourceBackedGraph::insert_unique_result(
  self : SourceBackedGraph,
  binding_base : String,
  constructor_name : String,
) -> SourceGraphOperationResultJson raise Failure {
  let doc = match source_graph_current_doc(self) {
    Ok(doc) => doc
    Err(message) =>
      return source_graph_result_json_for_graph(self, false, Some(message))
  }
  let binding = next_source_binding(doc, binding_base)
  let operation = GraphOperation(
    AddNode(source_graph_node_payload(binding, constructor_name)),
  )
  self.apply_operation(operation)
}

///|
fn source_graph_insert_unique_result(
  handle : Int32,
  binding_base : String,
  constructor_name : String,
) -> SourceGraphOperationResultJson raise Failure {
  let graph = match source_graph_by_handle(handle) {
    Some(graph) => graph
    None =>
      return source_graph_operation_result_json(
        false,
        "",
        ["source graph handle not found"],
        0,
        Some("source graph handle not found"),
      )
  }
  graph.insert_unique_result(binding_base, constructor_name)
}

///|
fn source_graph_connect_sample_result(
  handle : Int32,
) -> SourceGraphOperationResultJson raise Failure {
  let graph = match source_graph_by_handle(handle) {
    Some(graph) => graph
    None =>
      return source_graph_operation_result_json(
        false,
        "",
        ["source graph handle not found"],
        0,
        Some("source graph handle not found"),
      )
  }
  let doc = match source_graph_current_doc(graph) {
    Ok(doc) => doc
    Err(message) =>
      return source_graph_result_json_for_graph(graph, false, Some(message))
  }
  let nodes = doc.nodes()
  guard nodes.length() >= 2 else {
    return source_graph_result_json_for_graph(
      graph,
      false,
      Some("sample connect needs at least two nodes"),
    )
  }
  let source = NodeId(nodes[0].id())
  let target = NodeId(nodes[1].id())
  graph.apply_operation(
    GraphOperation(ConnectPorts(source, "out", target, "input")),
  )
}

///|
pub fn source_graph_insert_unique(
  handle : Int32,
  binding_base : String,
  constructor_name : String,
) -> String raise Failure {
  ToJson::to_json(
    source_graph_insert_unique_result(handle, binding_base, constructor_name),
  ).stringify()
}

///|
pub fn sample_graph_dsl_source() -> String {
  "osc = sine(freq: 440Hz)\nmeter = scope()"
}

///|
pub fn create_source_graph(source : String) -> Int32 {
  let handle = canvas_instances.length()
  let source_id = source_graph_source_id(handle)
  canvas_instances.push(Some(Source(SourceBackedGraph(source_id, source))))
  handle
}

///|
pub fn try_destroy_source_graph(handle : Int32) -> Bool {
  match canvas_backing(handle) {
    Some(Source(graph)) => {
      graph.dispose()
      canvas_instances[handle] = None
      true
    }
    Some(Runtime(_)) => false
    None => true
  }
}

///|
pub fn destroy_source_graph(handle : Int32) -> Unit {
  ignore(try_destroy_source_graph(handle))
}

///|
pub fn get_source_graph_source(handle : Int32) -> String {
  match source_graph_by_handle(handle) {
    Some(graph) => graph.source
    None => ""
  }
}

///|
/// Subscribe to settle notifications for a registered source-backed graph. The
/// source panel's reactive `custom_sub` uses this to replace the old 250ms
/// poll: `listener` fires after every live-graph update (any mutation
/// origin), and the panel pulls `get_source_graph_source` on the ping. Returns
/// `None` for an unknown handle.
fn source_graph_subscribe(
  handle : Int32,
  listener : () -> Unit,
) -> SourceGraphSubscription? {
  match source_graph_by_handle(handle) {
    Some(graph) => Some(graph.subscribe(listener))
    None => None
  }
}

///|
fn set_source_graph_source_checked(
  handle : Int32,
  source : String,
) -> SourceGraphOperationResultJson raise Failure {
  let graph = match source_graph_by_handle(handle) {
    Some(graph) => graph
    None =>
      return source_graph_operation_result_json(
        false,
        "",
        ["source graph handle not found"],
        0,
        Some("source graph handle not found"),
      )
  }
  // A stopped parser refuses before canonical source changes.
  graph.raise_if_stopped()
  graph.source = source
  graph.attachment_reset(source)
  match source_graph_current_doc(graph) {
    Ok(doc) => {
      // Reset/init path: tokens survive content-preserving edits but a reorder
      // churns them (residual limitation), so prune by token existence.
      graph.prune_selection_to_doc(doc)
      source_graph_result_json_for_graph(graph, true, None)
    }
    Err(message) =>
      source_graph_result_json_for_graph(graph, false, Some(message))
  }
}

///|
pub fn set_source_graph_source(
  handle : Int32,
  source : String,
) -> Unit raise Failure {
  ignore(set_source_graph_source_checked(handle, source))
}

///|
pub fn set_source_graph_source_result(
  handle : Int32,
  source : String,
) -> String raise Failure {
  ToJson::to_json(set_source_graph_source_checked(handle, source)).stringify()
}

///|
#warnings("-unused_value")
fn source_graph_pointer_down(
  handle : Int32,
  node_id : String,
  sx : Double,
  sy : Double,
) -> Unit {
  match source_graph_by_handle(handle) {
    Some(graph) => ignore(graph.pointer_down(node_id, sx, sy))
    None => ()
  }
}

///|
#warnings("-unused_value")
fn source_graph_pointer_move(handle : Int32, sx : Double, sy : Double) -> Unit {
  match source_graph_by_handle(handle) {
    Some(graph) => graph.pointer_move(sx, sy)
    None => ()
  }
}

///|
#warnings("-unused_value")
fn source_graph_pointer_up(
  handle : Int32,
  node_id : String,
  target_port_id : String,
  additive : Bool,
) -> Unit {
  match source_graph_by_handle(handle) {
    Some(graph) => graph.pointer_up(node_id, target_port_id, additive)
    None => ()
  }
}

///|
#warnings("-unused_value")
fn source_graph_pointer_interrupt(handle : Int32) -> Unit {
  match source_graph_by_handle(handle) {
    Some(graph) => graph.pointer_interrupt()
    None => ()
  }
}

///|
fn source_render_state_string(
  graph : SourceBackedGraph,
  state : CanvasState,
  validation : Array[ValidationJson],
) -> String {
  let input_compatibility = match graph.current_result() {
    Ok(_) => input_compatibility_for_render_state(state)
    Err(_) => []
  }
  let rendered = workflow_canvas_host_policy().render_state_json(
    state,
    validation,
    graph.selected_edge,
    input_compatibility,
  )
  match source_graph_doc_for_render(graph) {
    Some(doc) => {
      // Index the doc's nodes by token once so per-node param resolution is
      // O(1); resolving each canvas node back through find_node_by_id would be
      // O(n) per node, i.e. O(n²) over the render.
      let node_index : Map[String, @graph_dsl.GraphNode] = Map::from_array(
        doc.nodes().map(fn(graph_node) { (graph_node.id(), graph_node) }),
      )
      {
        ..rendered,
        nodes: state.document.nodes.map(fn(node) {
          source_node_to_json(node_index, node)
        }),
      }
      .to_json()
      .stringify()
    }
    None => rendered.to_json().stringify()
  }
}

///|
fn SourceBackedGraph::render_state_json(self : SourceBackedGraph) -> String {
  let state = source_graph_canvas_state(self)
  source_render_state_string(self, state, source_graph_validation(self))
}

///|
pub fn get_source_graph_render_state(handle : Int32) -> String {
  match source_graph_by_handle(handle) {
    Some(graph) => graph.render_state_json()
    None =>
      render_state_string(empty_source_canvas_state(), [
        {
          severity: "error",
          message: "source graph handle not found",
          node_id: None,
        },
      ])
  }
}

///|
pub fn get_source_graph_action_log(handle : Int32) -> String {
  match source_graph_by_handle(handle) {
    Some(graph) => Json(graph.action_log).stringify()
    None => Json(([] : Array[GraphOperation])).stringify()
  }
}

///|
fn SourceBackedGraph::apply_operation(
  self : SourceBackedGraph,
  operation : GraphOperation,
) -> SourceGraphOperationResultJson raise Failure {
  let doc = match source_graph_current_doc(self) {
    Ok(doc) => doc
    Err(message) =>
      return source_graph_result_json_for_graph(self, false, Some(message))
  }
  let lowered = match lower_source_operation(doc, operation) {
    Ok(edit) => edit
    Err(message) =>
      return source_graph_result_json_for_graph(self, false, Some(message))
  }
  match self.apply_source_edit(lowered) {
    Ok(new_doc) => {
      self.sync_local_operation_state(doc, new_doc, operation)
      self.append_operation(realized_source_operation(new_doc, operation))
      source_graph_result_json_for_graph(self, true, None)
    }
    Err(message) =>
      source_graph_result_json_for_graph(self, false, Some(message))
  }
}

///|
pub fn apply_source_graph_operation(
  handle : Int32,
  operation_json : String,
) -> String raise Failure {
  let graph = match source_graph_by_handle(handle) {
    Some(graph) => graph
    None =>
      return source_graph_operation_result(
        false,
        "",
        ["source graph handle not found"],
        0,
        Some("source graph handle not found"),
      )
  }
  let operation = match decode_graph_operation(operation_json) {
    Ok(operation) => operation
    Err(message) =>
      return source_graph_result_for_graph(graph, false, Some(message))
  }
  ToJson::to_json(graph.apply_operation(operation)).stringify()
}
