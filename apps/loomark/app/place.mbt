///|
/// What a URL of Loomark names.
#derive(Eq)
priv enum Route {
  AtIndex
  AtDocument(DocumentId)
}

///|
/// Where the person is. The URL follows from it and from the mounted document.
#derive(Eq)
priv enum Place {
  /// Inside another page, without URLs. With a document, it is waited for.
  Embedded(DocumentId?)
  /// The index is in front. With a document, its link is waited for or failed.
  Index(DocumentId?)
  /// The Editor is in front.
  Editor(Next)
}

///|
#derive(Eq)
priv enum Next {
  /// Only while a document is mounted, like `Chosen`.
  Stay
  /// Chosen beside the text. The document and its URL stay until this one is
  /// ready.
  Chosen(DocumentId)
  /// The URL names something that the Editor does not show yet.
  Linked(Route)
}

///|
/// The deletion that the person is asked about.
#derive(Eq)
priv struct Confirmation {
  id : DocumentId
  /// Asked from a card of the index, or else beside the text.
  from_card : Bool
}

///|
fn Route::href(self : Self) -> String {
  match self {
    AtIndex => "#/"
    AtDocument(id) => document_href(id)
  }
}

///|
fn Route::document(self : Self) -> DocumentId? {
  match self {
    AtIndex => None
    AtDocument(id) => Some(id)
  }
}

///|
/// `None` if the URL names nothing in Loomark.
fn Route::parse(url : @url.Url) -> Route? {
  match index_route(url) {
    Some(IndexPage) => Some(AtIndex)
    Some(CardFromIndex(id)) => Some(AtDocument(id))
    Some(NewFromIndex) | None => None
  }
}

///|
fn startup_place(url : @url.Url?) -> Place {
  Index(url.bind(Route::parse).bind(Route::document))
}

///|
/// The document that the person waits for.
fn Place::waits_for(self : Self) -> DocumentId? {
  match self {
    Embedded(id) | Index(id) => id
    Editor(Chosen(id) | Linked(AtDocument(id))) => Some(id)
    Editor(Stay | Linked(AtIndex)) => None
  }
}

///|
/// The mounted document is in front, and nothing is waited for.
fn Place::with_document_in_front(self : Self) -> Place {
  match self {
    Embedded(_) => Embedded(None)
    Index(_) | Editor(_) => Editor(Stay)
  }
}

///|
/// Give up what was chosen without a URL.
fn Place::without_choice(self : Self) -> Place {
  match self {
    Embedded(_) => Embedded(None)
    Editor(Chosen(_)) => Editor(Stay)
    Index(_) | Editor(Stay | Linked(_)) => self
  }
}

///|
/// What the URL has to name. An embedded Loomark has none.
fn Model::route(self : Self) -> Route? {
  match self.place {
    Embedded(_) => None
    Index(None) => Some(AtIndex)
    Index(Some(id)) => Some(AtDocument(id))
    Editor(Linked(route)) => Some(route)
    Editor(Stay | Chosen(_)) => self.mounted().map(id => AtDocument(id))
  }
}

///|
fn Model::mounted(self : Self) -> DocumentId? {
  match self.page {
    Editing(editing) => Some(editing.id())
    Loading(_, _) | OpeningNew(_, _) | Recovery(_) => None
  }
}

///|
/// The mounted document may be left for another one.
fn Model::can_change_document(self : Self) -> Bool {
  self.page is Editing(editing) && !editing.composing && self.confirming is None
}

///|
/// An import that is being read opens afterwards, unless the person goes
/// elsewhere before.
fn Model::expects_import(self : Self) -> Bool {
  self.imports.contains(self.navigation_epoch)
}

///|
/// The document that the person waits for, if its text could not be read.
fn Model::failed_download(self : Self) -> DocumentId? {
  self.place
  .waits_for()
  .filter(id => self.workspace.download_state(id) is Some(DownloadFailed))
}

///|
priv enum RouteResolution {
  Found
  Pending
  Missing
  Unavailable
}

///|
fn resolve_route(model : Model, id : DocumentId) -> RouteResolution {
  let { workspace, .. } = model
  if workspace.is_listed(id) {
    return Found
  }
  match workspace.session() {
    Checking(_) => Pending
    SessionUnavailable => Unavailable
    SignedOut | SigningOut(_, _) | SignOutFailed(_, _) => Missing
    SignedIn(_, _, check=Some(_)) => Pending
    SignedIn(_, _, check=None) =>
      match workspace.catalog_status() {
        Idle | Loading(_) => Pending
        Ready => Missing
        Unavailable => Unavailable
      }
  }
}

///|
/// The URL that the browser shows now, whoever changed it. An embedded Loomark
/// does not hear of it.
fn follow_url(
  model : Model,
  url : @url.Url,
  io : Array[@sync_core.IoEffect],
  remember_hint : (DocumentId) -> Cmd,
) -> (Model, Cmd) {
  let (route, correction) = match Route::parse(url) {
    Some(route) => (route, none)
    None => (Route::AtIndex, @nav.replace_url("#/"))
  }
  guard model.route() != Some(route) else { return (model, correction) }
  let place : Place = if model.place is Editor(_) && model.mounted() is Some(id) {
    Editor(if route == AtDocument(id) { Stay } else { Linked(route) })
  } else {
    Index(route.document())
  }
  let model = interrupt_sign_in({ ..model.navigated(), place, })
  guard route is AtDocument(id) else { return (model, correction) }
  apply_ws(model, model.workspace.download(id), io, remember_hint)
}

///|
/// How the browser history gets from one URL to another.
fn history(before : Route?, after : Route?) -> Cmd {
  match (before, after) {
    (Some(before), Some(after)) if before != after =>
      match (before, after) {
        (AtIndex, _) => @browser.push_document(after.href())
        (AtDocument(_), AtDocument(_)) =>
          @browser.replace_document(after.href())
        (AtDocument(_), AtIndex) => @nav.replace_url(after.href())
      }
    _ => none
  }
}

///|
/// Answers arrive late, so what they change for the person is decided after
/// every event. The order of the three rules matters: a document that is ready
/// is opened directly, and not after a blank one.
fn settle(
  model : Model,
  emit : Emit[Msg],
  editor : MarkdownEditor,
  io : Array[@sync_core.IoEffect],
  remember_hint : (DocumentId) -> Cmd,
  fresh_id~ : () -> DocumentId?,
) -> (Model, Cmd) {
  let model = model.without_pointless_confirmation().without_lost_holds()
  let (model, opened) = continue_waiting(model, emit, editor, io, remember_hint)
  let (model, left) = leave_lost_document(
    model,
    emit,
    editor,
    remember_hint,
    fresh_id~,
  )
  (model, batch([opened, left]))
}

///|
fn can_be_deleted(workspace : Workspace, id : DocumentId) -> Bool {
  workspace.is_listed(id) &&
  workspace.find(id) is Some(doc) &&
  !doc.is_deleting()
}

///|
/// Nobody can answer about a document that is gone or already being deleted.
fn Model::without_pointless_confirmation(self : Self) -> Self {
  if self.confirming is Some({ id, .. }) && !can_be_deleted(self.workspace, id) {
    { ..self, confirming: None, }
  } else {
    self
  }
}

///|
/// The Editor cannot go on with the mounted document: it is gone or being
/// deleted, or it belongs to another account than the one signed in now.
/// Signing out alone changes nothing on the screen.
fn Model::has_lost_document(self : Self) -> Bool {
  guard self.page is Editing({ target: Registered(id), composing, .. }) else {
    return false
  }
  match self.workspace.find(id) {
    None => true
    Some(doc) =>
      doc.is_deleting() ||
      (
        !composing &&
        self.workspace.current_account() is Some(_) &&
        !self.workspace.is_visible(doc)
      )
  }
}

///|
/// A document that is lost takes its IME composition with it, and no import
/// opens afterwards. So neither holds up what the person waits for.
fn Model::without_lost_holds(self : Self) -> Self {
  guard self.has_lost_document() && self.page is Editing(editing) else {
    return self
  }
  { ..self.navigated(), page: Editing({ ..editing, composing: false, }), }
}

///|
/// Continue with what the person waits for, as far as possible now.
fn continue_waiting(
  model : Model,
  emit : Emit[Msg],
  editor : MarkdownEditor,
  io : Array[@sync_core.IoEffect],
  remember_hint : (DocumentId) -> Cmd,
) -> (Model, Cmd) {
  guard model.page is Editing(editing) &&
    model.can_change_document() &&
    !model.expects_import() else {
    return (model, none)
  }
  if model.place is Editor(Linked(AtIndex)) {
    return ({ ..model, place: Index(None), }, none)
  }
  guard model.place.waits_for() is Some(id) else { return (model, none) }
  match (resolve_route(model, id), model.workspace.download_state(id)) {
    (Missing, _) => {
      let place : Place = match model.place {
        Index(_) | Editor(Linked(_)) => Index(None)
        place => place.without_choice()
      }
      ({ ..model, place, }, none)
    }
    // The Editor may not show another document than the URL names.
    (Unavailable, _) | (Found, Some(DownloadFailed)) if model.place
      is Editor(Linked(_)) => ({ ..model, place: Index(Some(id)), }, none)
    (Unavailable, _) =>
      ({ ..model, place: model.place.without_choice(), }, none)
    (Found, Some(NotStarted)) =>
      apply_ws(model, model.workspace.download(id), io, remember_hint)
    (Found, None) if model.workspace.find(id) is Some(doc) && !doc.is_deleting() => {
      let model = { ..model, place: model.place.with_document_in_front(), }
      if id == editing.id() {
        (model, none)
      } else {
        activate_doc(model, editing, id, emit, editor, remember_hint)
      }
    }
    _ => (model, none)
  }
}

///|
/// Something else takes the place of a document that is lost.
fn leave_lost_document(
  model : Model,
  emit : Emit[Msg],
  editor : MarkdownEditor,
  remember_hint : (DocumentId) -> Cmd,
  fresh_id~ : () -> DocumentId?,
) -> (Model, Cmd) {
  guard model.has_lost_document() && model.page is Editing(editing) else {
    return (model, none)
  }
  let id = editing.id()
  if next_local_doc(model.workspace, excluding=id) is Some(next) {
    return activate_doc(model, editing, next, emit, editor, remember_hint)
  }
  if fresh_id() is Some(draft) && !model.workspace.contains_id(draft) {
    return mount_doc(
      model,
      Draft(draft),
      "",
      editing.mode,
      editing.generation + 1,
      emit,
      editor,
    )
  }
  let place = match model.place {
    // The URL still names the document that was left.
    Editor(Stay | Chosen(_)) => Place::Editor(Linked(AtDocument(id)))
    place => place
  }
  (
    { ..model, page: OpeningNew(editing.mode, editing.generation + 1), place, },
    none,
  )
}
