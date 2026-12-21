///|
using @rabbita {type Cmd, type Emit, type Html, type Val}

///|
using @html {type Attrs}

///|
using @editor {type MarkdownEditor}

///|
using @sync_core {
  type AccountId,
  type ChangeTime,
  type Doc,
  type DocumentId,
  type OpenFailure,
  type Workspace,
}

///|
using @cmd {batch, none}

///|
#derive(Eq)
priv enum Page {
  /// What to open when nothing is stored yet.
  Loading(CreationIntent, DocumentId?)
  OpeningNew(EditorMode, Int32)
  Editing(EditingDocument)
  Recovery(OpenFailure)
}

///|
#derive(Eq)
priv struct Model {
  page : Page
  compact : Bool
  workspace : Workspace
  /// Whether the Document index or the Editor is in front.
  screen : Screen
  /// The Document index, kept while the Editor is in front so Back returns
  /// to the same search, scroll position, and card. An embedded Loomark
  /// never draws it.
  index : @document_index.DocumentIndex[DocumentId]
  sign_in : @sign_in.SignIn
  focus_mode : Bool
  imports_pending : Int32
  /// Explicit navigation invalidates activation, never the file read itself.
  navigation_epoch : Int32
}

///|
#derive(Eq)
priv enum Screen {
  Browsing(Browsing)
  Writing(Position)
  Embedded
}

///|
#derive(Eq)
priv struct Browsing {
  position : Position
  card_deletion : DocumentId?
}

///|
#derive(Eq)
priv enum Position {
  AtIndex
  OpeningLink(DocumentId, AccountId?)
  AtDocument(DocumentId)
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
    Editing({ target: Saved(id), .. }) => self.workspace.find(id)
    Editing({ target: Draft(_), .. })
    | Loading(_, _)
    | OpeningNew(_, _)
    | Recovery(_) => None
  }
}

///|
fn Model::active_text(self : Self) -> String {
  self.active_doc().map_or("", doc => doc.text)
}

///|
#derive(Eq)
priv struct Activation {
  id : DocumentId
  generation : Int32
}

///|
#derive(Eq)
priv enum EditingTarget {
  /// An untouched blank document not yet registered in `Workspace`.
  Draft(DocumentId)
  /// A document registered in `Workspace`.
  Saved(DocumentId)
}

///|
fn EditingTarget::id(self : Self) -> DocumentId {
  match self {
    Draft(id) | Saved(id) => id
  }
}

///|
#derive(Eq)
priv struct EditingDocument {
  target : EditingTarget
  generation : Int32
  delete_target : DocumentId?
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
fn EditingDocument::activation(self : Self) -> Activation {
  { id: self.target.id(), generation: self.generation, }
}

///|
#derive(Eq)
priv enum CreationIntent {
  NewDocument
  Example(String)
}

///|
priv enum Msg {
  Notify(String)
  Sync(@sync_store.Msg)
  NotificationFocusReturn
  AuthenticationReturned(Bool)
  ExampleSelected(Activation, String)
  /// Editor input, stamped with the device clock when it happened.
  InputChanged(Int32, @editor.InputEdit, ChangeTime)
  TextChanged(Int32, @text_change.TextChange, ChangeTime)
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
  PreviewEvent(@editor.EditorEvent)
  PaneEngaged(ScrollPane)
  ViewportChanged(Double)
  VisibilityChanged(Bool)
  PageRestored
  RetryAccount
  StartSync(DocumentId)
  AcceptRemote(DocumentId)
  RetrySync(DocumentId)
  RetrySave(DocumentId)
  RetryOpen(DocumentId)
  DocumentSelected(DocumentId)
  CreateRequested
  RetryOpeningNewCreation
  DeleteRequested(DocumentId)
  DeleteCancelled
  DeleteConfirmed(DocumentId)
  SignIn(@sign_in.Event)
  LogoutRequested
  IndexMsg(@document_index.Msg[DocumentId])
  UrlRequested(@url.UrlRequest)
  UrlChanged(@url.Url)
  NotesRequested(Bool)
  IndexDeleteRequested(DocumentId)
}
