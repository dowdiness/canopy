///|
#derive(Eq)
pub enum EditorMode {
  Text
  Structure
}

///|
#derive(Eq)
pub enum BottomTab {
  Problems
  OpLog
  Patch
  History
  CrdtState
  Graphviz
  IncrGraph
  IncrCanvas
}

///|
/// One row group in the Patch panel: a structural intent (op label, same
/// shape as the Op Log entry) paired with the `SpanEdit`s that the editor
/// produced for it. Empty `edits` is legal — pure navigation ops like
/// `Select` resolve to zero text changes.
/// `changes` is a per-entry snapshot of `StructuredChange` events captured
/// at the edit point, so historical display shows the right diff for each
/// entry — not the latest reconcile's trace.
pub(all) struct PatchEntry {
  op_label : String
  edits : Array[@canopy_core.SpanEdit]
  changes : Array[@canopy_core.StructuredChange]
}

///|
#derive(Eq)
pub enum PanelId {
  Outline
  Inspector
  Bottom
}

///|
pub struct WorkspaceLayout {
  outline_visible : Bool
  inspector_visible : Bool
  bottom_visible : Bool
  outline_resize : @resizable.Model
}

///|
#derive(Eq)
pub enum SyncStatus {
  Offline
  Connecting
  Connected
  Error
}

///|
using @overlay {
  type OverlayState,
  type OverlayMsg,
  type OverlayOutput,
  type OverlayEffect,
}

///|
struct ActionOverlayHost {
  active : (@lambda_edits.ActionContext, OverlayState, Int32)?
  next_token : Int32
}

///|
fn ActionOverlayHost::empty() -> ActionOverlayHost {
  { active: None, next_token: 1, }
}

///|
fn ActionOverlayHost::mount(
  self : ActionOverlayHost,
  context : @lambda_edits.ActionContext,
  state : OverlayState,
) -> ActionOverlayHost {
  {
    active: Some((context, state, self.next_token)),
    next_token: self.next_token + 1,
  }
}

///|
fn ActionOverlayHost::set_state(
  self : ActionOverlayHost,
  state : OverlayState,
) -> ActionOverlayHost {
  match self.active {
    Some((context, _, token)) =>
      { ..self, active: Some((context, state, token)), }
    None => self
  }
}

///|
fn ActionOverlayHost::active_for_token(
  self : ActionOverlayHost,
  token : Int32,
) -> (@lambda_edits.ActionContext, OverlayState, Int32)? {
  match self.active {
    Some((context, state, active_token)) =>
      if active_token == token {
        Some((context, state, active_token))
      } else {
        None
      }
    None => None
  }
}

///|
fn ActionOverlayHost::close(self : ActionOverlayHost) -> ActionOverlayHost {
  { ..self, active: None, }
}

///|
pub struct Model {
  editor : @editor.SyncEditor[@ast.Term]
  // FFI handle for this editor, used to drive handle-keyed FFI (file I/O).
  handle : Int32
  companion : @lambda.LambdaCompanion
  outline_state : @proj.TreeEditorState[@ast.Term]
  cm_id : String
  mounted : Bool
  mode : EditorMode
  // Stamps Structure-mode subscriptions so queued callbacks from prior mounts are inert.
  structure_generation : Int32
  workspace : WorkspaceLayout
  selected_node : String?
  diagnostics_open : Bool
  next_timestamp : Int32
  bottom_tab : BottomTab
  sync_status : SyncStatus
  overlay : ActionOverlayHost
  scope_map : Map[@canopy_core.NodeId, @scope.ScopeAnnotation]
  highlight_set : @immut/hashset.HashSet[@canopy_core.NodeId]
  // Outline drag-and-drop state
  drag_source : @canopy_core.NodeId?
  // Self-healing navigation cursor reused across consecutive arrow key presses.
  // Automatically re-resolves if selection or projection changes.
  mut nav_cursor : @canopy_core.ProjCursor?
  drop_target_id : @canopy_core.NodeId?
  drop_position : @canopy_core.DropPosition?
  // Inspector traceability: rolling log of structural intents (most recent last).
  // Mutated in place; capped to MAX_INTENT_LOG entries to keep render cheap.
  intent_log : Array[String]
  // Inspector traceability: rolling log of (op, SpanEdits) pairs, most recent
  // last. Capped to MAX_PATCH_LOG. Every accepted Structure mutation reaches
  // the model-owned `commit_tree_edit` path and records its produced edits.
  patch_log : Array[PatchEntry]
  // Model-owned tap on the parser's incr Runtime. Created once at init so it
  // observes memo events across the whole session, not per render. Reads via
  // `snapshot()` for the IncrGraph bottom-panel tab.
  incr_tap : @visualizer.RecomputeTap
  // Ideal-local interaction state for the direct @spatial Incr canvas.
  priv incr_canvas : IncrCanvasState
}
