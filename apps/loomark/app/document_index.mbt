///|
priv enum IndexRoute {
  IndexPage
  NewFromIndex
  CardFromIndex(DocumentId)
}

///|
fn index_route(url : @url.Url) -> IndexRoute? {
  let fragment = url.fragment.unwrap_or("")
  let path = fragment.strip_prefix("#").unwrap_or(fragment[:])
  match path {
    "" | "/" => Some(IndexPage)
    "/new" => Some(NewFromIndex)
    _ =>
      path
      .strip_prefix("/d/")
      .bind(raw => {
        Some(CardFromIndex(DocumentId::parse(raw.to_owned()))) catch {
          _ => None
        }
      })
  }
}

///|
fn document_href(id : DocumentId) -> String {
  "#/d/\{id}"
}

///|
fn startup_screen(url : @url.Url?) -> Screen {
  let position = match url.bind(index_route) {
    Some(CardFromIndex(id)) => Position::AtDocument(id)
    _ => AtIndex
  }
  Browsing({ position, card_deletion: None, })
}

///|
fn empty_index() -> @document_index.DocumentIndex[DocumentId] {
  @document_index.DocumentIndex([][:], new_href="#/new")
}

///|
fn index_seeds(
  model : Model,
  editing : EditingDocument,
) -> Array[@document_index.Seed[DocumentId]] {
  listed_rows(model, editing).map(row => {
    let (changed_at, seed) = row
    let id = seed.docid()
    @document_index.Seed::{
      key: id,
      href: document_href(id),
      text: seed.source(),
      changed_at: changed_at.value(),
      status: seed.status(),
      deletion: seed.deletion(),
      opening: if model.opening != Some(id) {
        Idle
      } else if model.failed_download() == Some(id) {
        Retryable
      } else {
        Loading
      },
    }
  })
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
/// The document that the person waits for, if its text could not be read.
fn Model::failed_download(self : Self) -> DocumentId? {
  self.opening.filter(id => {
    self.workspace.download_state(id) is Some(DownloadFailed)
  })
}

///|
priv enum Browse {
  Handled(Model, Cmd)
  Forward(Model, Msg)
}

///|
fn with_browsing(model : Model, browsing : Browsing) -> Model {
  { ..model, index: model.index.shown(), screen: Browsing(browsing), }
}

///|
fn enter_editor(model : Model, command : Cmd) -> (Model, Cmd) {
  guard model.page is Editing(editing) else { return (model, command) }
  let position = match model.screen {
    Browsing({ position, .. }) | Writing(position) => position
    Embedded => return (model, command)
  }
  let named = editing.id()
  let history = match position {
    AtDocument(current) if current == named => none
    _ => position.navigate(document_href(named))
  }
  (
    {
      ..model,
      index: model.index.covered(),
      screen: Writing(AtDocument(named)),
    },
    batch([command, history]),
  )
}

///|
fn Position::navigate(self : Self, href : String) -> Cmd {
  match self {
    AtIndex => @browser.push_document(href)
    AtDocument(_) => @browser.replace_document(href)
  }
}

///|
fn Model::cancel_selection(self : Self) -> Self {
  { ..self, opening: None, }
}

///|
fn return_to_index(model : Model, editing : EditingDocument) -> Model {
  let seeds = index_seeds(model, editing)
  {
    ..model,
    screen: Browsing({ position: AtIndex, card_deletion: None, }),
    index: model.index.returned_from(seeds[:], key=editing.id()),
  }
}

///|
fn browse(model : Model, msg : Msg) -> Browse {
  if msg is UrlChanged(url) && !(model.screen is Embedded) {
    return accept_url(model, url)
  }
  guard model.page is Editing(editing) else { return Forward(model, msg) }
  match (model.screen, msg) {
    (Browsing(browsing), msg) => browse_index(model, browsing, editing, msg)
    (_, DocumentSelected(_)) => Forward(model.navigated(), msg)
    (Writing(AtDocument(_)), NotesRequested(back)) =>
      Handled(
        {
          ..model.navigated().cancel_selection(),
          screen: Writing(AtDocument(editing.id())),
        },
        if back {
          @nav.back()
        } else {
          @nav.push_url("#/")
        },
      )
    (
      _,
      UrlRequested(_)
      | UrlChanged(_)
      | IndexDeleteRequested(_)
      | NotesRequested(_),
    ) => Handled(model, none)
    _ => Forward(model, msg)
  }
}

///|
fn browse_index(
  model : Model,
  browsing : Browsing,
  editing : EditingDocument,
  msg : Msg,
) -> Browse {
  match msg {
    DocumentSelected(id) => open_from_index(model, browsing, id)
    UrlRequested(Internal(url)) =>
      match index_route(url) {
        Some(CardFromIndex(id)) => open_from_index(model, browsing, id)
        Some(NewFromIndex) => Forward(model, CreateRequested)
        _ => Handled(model, @nav.push_url("#" + url.fragment.unwrap_or("/")))
      }
    UrlRequested(External(href)) => Handled(model, @nav.load(href))
    IndexDeleteRequested(id) =>
      Forward(
        with_browsing(model, { ..browsing, card_deletion: Some(id), }),
        DeleteRequested(id),
      )
    DeleteRequested(_) =>
      Forward(with_browsing(model, { ..browsing, card_deletion: None, }), msg)
    DeleteCancelled if browsing.card_deletion is Some(id) &&
      editing.delete_target is Some(_) =>
      Handled(
        with_browsing(
          { ..model, page: Editing({ ..editing, delete_target: None, }), },
          { ..browsing, card_deletion: None, },
        ),
        @browser.focus_after_render(@document_index.card_delete_dom_id(id)),
      )
    NotesRequested(_) => Handled(model, none)
    _ => Forward(model, msg)
  }
}

///|
fn open_from_index(
  model : Model,
  browsing : Browsing,
  id : DocumentId,
) -> Browse {
  let model = model.navigated()
  // The URL names a document while its text is read, so that Back gives it up.
  if model.workspace.is_remote_only(id) && browsing.position != AtDocument(id) {
    Handled(
      model.cancel_selection(),
      browsing.position.navigate(document_href(id)),
    )
  } else {
    Forward(model, DocumentSelected(id))
  }
}

///|
fn accept_url(model : Model, url : @url.Url) -> Browse {
  let route = index_route(url)
  let position = if route is Some(CardFromIndex(id)) {
    Position::AtDocument(id)
  } else {
    AtIndex
  }
  if model.screen is Writing(AtDocument(_) as current) && position == current {
    return Handled(model, none)
  }
  let model = model.navigated().cancel_selection()
  let model = match model.screen {
    Writing(_) if model.page is Editing(_) =>
      { ..model, screen: Writing(position), }
    Browsing(browsing) => with_browsing(model, { ..browsing, position, })
    _ => with_browsing(model, { position, card_deletion: None, })
  }
  match position {
    AtIndex =>
      Handled(
        model,
        if route is Some(IndexPage) {
          none
        } else {
          @nav.replace_url("#/")
        },
      )
    AtDocument(id) =>
      Forward({ ..model, opening: Some(id), }, DownloadRequested(id))
  }
}

///|
/// Continue with the document that the person waits for, as far as possible now.
fn settle_opening(
  model : Model,
  emit : Emit[Msg],
  editor : MarkdownEditor,
  io : Array[@sync_core.IoEffect],
  remember_hint : (DocumentId) -> Cmd,
) -> (Model, Cmd) {
  guard model.opening is Some(id) &&
    model.page is Editing(editing) &&
    editing.can_activate(model.workspace) &&
    editing.delete_target is None else {
    return (model, none)
  }
  let is_in_url = model.screen
    is (Browsing({ position: AtDocument(named), .. })
    | Writing(AtDocument(named))) &&
    named == id
  match (resolve_route(model, id), model.workspace.download_state(id)) {
    (Missing | Unavailable, _) if !is_in_url => (model.cancel_selection(), none)
    (Missing, _) =>
      (
        with_browsing(model.cancel_selection(), {
          position: AtIndex,
          card_deletion: None,
        }),
        @nav.replace_url("#/"),
      )
    // The Editor may not show another document than the URL names.
    (Unavailable, _) | (Found, Some(DownloadFailed)) if is_in_url &&
      model.screen is Writing(position) =>
      (with_browsing(model, { position, card_deletion: None, }), none)
    (Found, Some(NotStarted)) =>
      apply_ws(model, model.workspace.download(id), io, remember_hint)
    (Found, None) if model.workspace.find(id) is Some(doc) && !doc.is_deleting() => {
      let model = model.cancel_selection()
      if id == editing.id() {
        return enter_editor(model, none)
      }
      let (model, command) = activate_doc(
        model, editing, id, emit, editor, remember_hint,
      )
      enter_editor(model, command)
    }
    _ => (model, none)
  }
}

///|
fn settle_screen(model : Model) -> (Model, Cmd) {
  match (model.screen, model.page) {
    (Browsing(browsing), Editing(editing)) => {
      let seeds = index_seeds(model, editing)
      match browsing.card_deletion {
        // It belongs to an account that is not signed in any more.
        Some(id) if model.workspace.find(id) is Some(doc) &&
          !doc.is_deleting() &&
          !model.workspace.is_listed(id) =>
          (
            with_browsing({ ..model, index: model.index.listing(seeds[:]), }, {
              ..browsing,
              card_deletion: None,
            }),
            none,
          )
        Some(id) if !seeds.iter().any(seed => seed.key == id) => {
          let index = model.index.removed(
            seeds[:],
            key=id,
            announcement="Document deleted",
          )
          (
            with_browsing({ ..model, index, }, {
              ..browsing,
              card_deletion: None,
            }),
            none,
          )
        }
        _ => ({ ..model, index: model.index.listing(seeds[:]), }, none)
      }
    }
    (Writing(AtIndex), Editing(editing)) if !editing.composing =>
      (return_to_index(model, editing), none)
    (Writing(AtDocument(writing)), Editing(editing)) if writing != editing.id() &&
      model.opening != Some(writing) => {
      let named = editing.id()
      (
        { ..model, screen: Writing(AtDocument(named)), },
        @browser.replace_document(document_href(named)),
      )
    }
    _ => (model, none)
  }
}
