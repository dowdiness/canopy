///|
using @rabbita {type Cmd, type Emit, type Html, type Val}

///|
using @html {type Attrs}

///|
using @editor {type MarkdownEditor}

///|
using @workspace {
  type AccountId,
  type ChangeTime,
  type Doc,
  type DocumentId,
  type OpenFailure,
  type OperationId,
  type Workspace,
}

///|
using @cmd {batch, none}

///|
#derive(Eq)
priv enum Page {
  /// Compact viewport, and what to open when nothing is stored yet.
  Loading(Bool, CreationIntent)
  Editing(EditingDocument)
  Recovery(OpenFailure, Bool)
}

///|
#derive(Eq)
priv struct Model {
  page : Page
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
/// Which screen is in front. The Editor always holds a document, so the
/// Document index can show over it, and choosing a card is a Document switch.
#derive(Eq)
priv enum Screen {
  Browsing(Browsing)
  /// The Editor is in front.
  Writing(Position)
  /// Loomark is embedded in another page: the Editor alone, with no index.
  Embedded
}

///|
#derive(Eq)
priv struct Browsing {
  position : Position
  /// The document whose deletion was asked for from its card, so focus
  /// returns to the card rather than to Recent documents.
  card_deletion : DocumentId?
}

///|
/// The same history entry can be in front of either screen. A pending link
/// survives a retired GET; abandoning it still occupies the document slot.
#derive(Eq)
priv enum Position {
  AtIndex
  OpeningLink(DocumentId)
  AtDocument(DocumentId)
}

///|
#derive(Eq)
priv enum ScrollPane {
  TextPane
  PreviewPane
}

///|
fn Model::with_page(self : Self, page : Page) -> Self {
  { ..self, page, }
}

///|
fn Model::with_workspace(self : Self, workspace : Workspace) -> Self {
  { ..self, workspace, }
}

///|
fn Model::active_doc(self : Self) -> Doc? {
  match self.page {
    Editing(editing) => self.workspace.find(editing.activation.id)
    Loading(_, _) | Recovery(_, _) => None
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
priv struct EditingDocument {
  activation : Activation
  deletion : DocumentDeletion
  composing : Bool
  mode : EditorMode
  menu_open : Bool
  compact : Bool
  preview : @editor.EditorState
  /// The reading position held in the pane being read since the latest
  /// Editor-mode change, until the user engages a pane or the text changes.
  reading_anchor : @viewport.ReadingAnchor?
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
#derive(Eq)
priv enum CreationIntent {
  NewDocument
  Example(String)
}

///|
#derive(Eq)
priv enum DocumentDeletion {
  NoDeletion
  DeleteConfirmation(DocumentId)
}

///|
#derive(Eq)
priv struct AccountControlsInput {
  session : @workspace.Session
  sign_in : @sign_in.View
}

///|
priv enum Msg {
  Notify(String)
  NotificationFocusReturn
  AuthenticationReturned(Bool)
  Opened(Result[@workspace.StoredWorkspace, OpenFailure])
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
  AutosaveElapsed(DocumentId)
  DocSaved(Int32, DocumentId, Bool)
  DocDeleted(Int32, DocumentId, Bool)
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
  DeleteRequested(DocumentId)
  DeleteCancelled
  DeleteConfirmed(DocumentId)
  SignIn(@sign_in.Event)
  LogoutRequested
  LogoutCompleted(Bool)
  AccountResolved(@workspace.AccountResult)
  DiscoveryCompleted(AccountId, @workspace.DiscoveryResult)
  RemoteFetched(AccountId, DocumentId, @workspace.RemoteResult)
  DeliveryCompleted(
    AccountId,
    DocumentId,
    OperationId,
    @workspace.DeliveryResult,
  )
  IndexMsg(@document_index.Msg[DocumentId])
  /// A card or New was followed in the Document index.
  UrlRequested(@url.UrlRequest)
  UrlChanged(@url.Url)
  /// `Notes` was chosen in the Editor toolbar.
  NotesRequested(Bool)
  /// Delete document was chosen on this document's card.
  IndexDeleteRequested(DocumentId)
}
