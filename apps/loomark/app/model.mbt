///|
using @rabbita {type Cmd, type Emit, type Html, type Val}

///|
using @html {type Attrs}

///|
using @editor {type MarkdownEditor}

///|
using @sync_core {
  type ChangeTime,
  type Doc,
  type DocumentId,
  type SaveState,
  type Workspace,
}

///|
using @cmd {batch, none}

///|
#derive(Eq)
priv enum Page {
  /// What to open when nothing is stored yet.
  Loading(CreationIntent, DocumentId?)
  Editing(EditingDocument)
  StorageUnavailable
}

///|
#derive(Eq)
priv struct Model {
  page : Page
  compact : Bool
  workspace : Workspace
  /// What this browser stores but Loomark cannot read, under its key.
  unreadable : Map[String, String]
  /// What would change the text under an IME composition. It goes on afterwards.
  held : Array[@sync_store.Msg]
  place : Place
  confirming : Confirmation?
  /// The Document index, kept while the Editor is in front so Back returns
  /// to the same search, scroll position, and card. An embedded Loomark
  /// never draws it.
  index : @document_index.DocumentIndex[DocumentId]
  sign_in : @sign_in.SignIn
  cli_tokens : @cli_token_panel.Panel
  focus_mode : Bool
  /// For every file that is being read, the epoch in which it was chosen.
  imports : Array[Int32]
  /// Advances when the person goes elsewhere. Imports from before still become
  /// documents, but do not open.
  navigation_epoch : Int32
}

///|
#derive(Eq)
priv enum ScrollPane {
  TextPane
  PreviewPane
}

///|
fn ScrollPane::name(self : Self) -> String {
  match self {
    TextPane => "text"
    PreviewPane => "preview"
  }
}

///|
#derive(Eq)
priv enum EditorMode {
  Text
  Preview
  /// `reading` is the pane the user last engaged; the other pane follows it.
  Split(reading~ : ScrollPane)
}

///|
fn EditorMode::kind(self : Self) -> @editor.Mode {
  match self {
    Text => Text
    Preview => Preview
    Split(..) => Split
  }
}

///|
fn EditorMode::reading_pane(self : Self) -> ScrollPane {
  match self {
    Text => TextPane
    Preview => PreviewPane
    Split(reading~) => reading
  }
}

///|
fn EditorMode::chosen(self : Self, kind : @editor.Mode) -> EditorMode {
  match kind {
    Text => Text
    Preview => Preview
    Split => Split(reading=self.reading_pane())
  }
}

///|
fn EditorMode::engaged(self : Self, pane : ScrollPane) -> EditorMode {
  match self {
    Split(..) => Split(reading=pane)
    mode => mode
  }
}

///|
fn Model::active_doc(self : Self) -> Doc? {
  match self.page {
    Editing({ target: Registered(id), .. }) => self.workspace.find(id)
    Editing({ target: Draft(_), .. }) | Loading(_, _) | StorageUnavailable =>
      None
  }
}

///|
fn Model::active_text(self : Self) -> String {
  self.active_doc().map_or("", Doc::text)
}

///|
#derive(Eq)
priv enum EditingTarget {
  /// An untouched blank document not yet registered in `Workspace`.
  Draft(DocumentId)
  /// A document registered in `Workspace`.
  Registered(DocumentId)
}

///|
fn EditingTarget::id(self : Self) -> DocumentId {
  match self {
    Draft(id) | Registered(id) => id
  }
}

///|
#derive(Eq)
priv struct EditingDocument {
  target : EditingTarget
  generation : Int32
  composing : Bool
  mode : EditorMode
  menu_open : Bool
  preview : @editor.EditorState
  /// The reading position held in the pane being read since the latest
  /// Editor-mode change, until the user engages a pane or the text changes.
  reading_anchor : @viewport.ReadingAnchor?
}

///|
fn EditingDocument::id(self : Self) -> DocumentId {
  self.target.id()
}

///|
#derive(Eq)
priv enum CreationIntent {
  NewDocument
  Example(String)
}

///|
/// What the application uses of the world around it.
priv struct Host {
  emit : Emit[Msg]
  editor : MarkdownEditor
  now : () -> ChangeTime
  ids : @sync_core.IdGen
  /// Do what the documents need from storage, the cloud, and timers.
  run : (Array[@sync_core.IoEffect]) -> Cmd
  /// Remember which document is being edited, for the next start.
  remember : (DocumentId) -> Cmd
}

///|
priv enum Msg {
  Notify(String)
  Sync(@sync_store.Msg)
  NotificationFocusReturn
  AuthenticationReturned(Bool)
  ExampleSelected(Int32, String)
  /// Editor input, stamped with the device clock when it happened.
  InputChanged(Int32, @editor.InputEdit, ChangeTime)
  TextChanged(Int32, @editor.TextEdit, ChangeTime)
  CompositionStarted(Int32)
  CompositionEnded(Int32)
  ModeSelected(@editor.Mode)
  FocusModeToggled
  ReadingAnchored(Int32, @viewport.ReadingAnchor)
  MenuToggled
  EscapePressed
  ImportFilesSelected(FixedArray[@browser.File])
  ImportReadCompleted(Int32, Result[Bytes, Error])
  ExportRequested
  UnreadableSaved
  PreviewEvent(@editor.EditorEvent)
  PaneEngaged(ScrollPane)
  ViewportChanged(Double)
  VisibilityChanged(Bool)
  PageRestored
  RetryAccount
  /// The signed-in account may have changed.
  RecheckAccount
  StartSync(DocumentId)
  AcceptRemote(DocumentId)
  RetryDocument(DocumentId)
  DownloadRequested(DocumentId)
  DocumentSelected(DocumentId)
  CreateRequested
  DeleteRequested(DocumentId)
  DeleteCancelled
  DeleteConfirmed(DocumentId)
  SignIn(@sign_in.Event)
  CliTokens(@cli_token_panel.Event)
  LogoutRequested
  IndexMsg(@document_index.Msg[DocumentId])
  UrlRequested(@url.UrlRequest)
  UrlChanged(@url.Url)
  NotesRequested(Bool)
  IndexDeleteRequested(DocumentId)
}
