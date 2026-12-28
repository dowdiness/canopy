///|
#warnings("-unused_constructor")
priv enum OverlayEvent {
  OverlayKeyPressed(String)
  OverlayNameCancel
}

///|
priv enum IncrCanvasMsg {
  PointerDown(Double, Double, Int32?)
  PointerMove(Double, Double, Int32?)
  PointerUp(Int32?)
  PointerCancel(Int32?)
  CaptureLost(Int32?)
  Wheel(Double, Int32, Bool, Double, Double)
}

///|
priv enum HistoryDirection {
  UndoHistory
  RedoHistory
}

///|
#warnings("-unused_constructor-unused_field")
priv enum Msg {
  // Mode & layout
  SetMode(EditorMode)
  TogglePanel(PanelId)
  OutlineResize(@resizable.Msg)
  SelectBottomTab(BottomTab)
  IncrCanvas(IncrCanvasMsg)
  // From Web Component events (inspector panel dispatch)
  StructuralEditRequested(op~ : String, node_id~ : String)
  // Undo/redo
  Undo
  Redo
  // File I/O — Open/Save trigger the host picker; FileLoaded carries the
  // chosen file's text back into the TEA loop (dispatched as a "file-loaded"
  // DOM CustomEvent by the host, see rabbita_dom_sub.mbt).
  OpenFile
  SaveFile
  FileLoaded(String)
  // Tree editing (outline collapse/expand)
  TreeEdited(@lambda_edits.TreeEditOp)
  // UI
  DismissPanels
  LoadExample(String)
  OutlineNodeClicked(String)
  // Keyboard navigation in outline — updates selection without stealing editor focus
  OutlineNavigate(String)
  // Keyboard structural edit in outline — CRDT round-trip
  OutlineStructuralEdit(@lambda_edits.TreeEditOp)
  // Open action overlay anchored to outline row, node from model.selected_node
  OpenActionOverlayFromOutline
  // Sync
  SyncStatusChanged(String)
  // Action overlay
  OpenActionOverlayForNode(String)
  ActionOverlay(OverlayEvent)
  ActionOverlayMsg(token~ : Int32, OverlayMsg)
  // Parent-stamped bridge for delayed overlay effects. The token is assigned
  // from the active host at scheduling time and rejects stale commands.
  ActionOverlayEffect(token~ : Int32, OverlayOutput)
  LongPressTriggeredForNode(String)
  // Outline drag-and-drop
  OutlineDragStart(@canopy_core.NodeId)
  OutlineDragOver(@canopy_core.NodeId, @canopy_core.DropPosition)
  OutlineDragLeave
  OutlineDrop(@canopy_core.NodeId, @canopy_core.DropPosition)
  OutlineDragEnd
  // Structure-mode Web Component communication.
  StructureNodeSelected(String)
  StructureTreeEdit(generation~ : Int32, @lambda_edits.TreeEditOp)
  StructureHistory(generation~ : Int32, HistoryDirection)
  ExternalCrdtChanged
  CmMounted
  CmChanges(@cm.ChangeEvent)
  CmSelectionChanged(@cm.SelRange)
  CmFocusChanged(Bool)
}
