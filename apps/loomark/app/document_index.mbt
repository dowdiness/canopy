// The Document index as the app hosts it: its cards are the Recent documents
// entries, and choosing one is a Document switch in the Editor behind it.

///|
/// What a URL fragment names, parsed once. Any other fragment, such as a
/// heading anchor followed in Preview, names nothing and leaves the screen.
priv enum IndexRoute {
  /// The Document index itself: no fragment, or `#/`.
  IndexPage
  NewFromIndex
  /// The document whose id the fragment holds.
  CardFromIndex(DocumentId)
}

///|
fn index_route(url : @url.Url) -> IndexRoute? {
  let fragment = url.fragment.unwrap_or("")
  let path = if fragment.has_prefix("#") {
    fragment.exact_view(start=1).to_owned()
  } else {
    fragment
  }
  if path == "" || path == "/" {
    Some(IndexPage)
  } else if path == "/new" {
    Some(NewFromIndex)
  } else if path.has_prefix("/d/") {
    let raw = path.exact_view(start=3).to_owned()
    let parsed = Some(DocumentId::parse(raw)) catch { _ => None }
    parsed.map(id => CardFromIndex(id))
  } else {
    None
  }
}

///|
fn document_href(id : DocumentId) -> String {
  "#/d/\{id}"
}

///|
/// The screen Loomark starts on: the document a startup URL names, otherwise
/// the Document index.
fn startup_screen(url : @url.Url?) -> Screen {
  let position = match url.bind(index_route) {
    Some(CardFromIndex(id)) => Position::OpeningLink(id)
    _ => AtIndex
  }
  Browsing({ position, card_deletion: None, })
}

///|
/// An index with nothing listed yet.
fn empty_index() -> @document_index.DocumentIndex[DocumentId] {
  @document_index.DocumentIndex([][:], new_href="#/new")
}

///|
fn index_seeds(
  model : Model,
  editing : EditingDocument,
) -> Array[@document_index.Seed[DocumentId]] {
  let opening = model.workspace.opening_remote
  let failed = model.workspace.open_failed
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
      opening: if failed == Some(id) {
        Retryable
      } else if opening == Some(id) {
        Loading
      } else {
        Idle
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
  if model.workspace.is_listed(id) {
    return Found
  }
  match model.workspace.session {
    Checking => Pending
    SessionUnavailable => Unavailable
    SignedIn(_, _) =>
      match model.workspace.catalog_status {
        Idle | Loading => Pending
        Ready => Missing
        Unavailable => Unavailable
      }
    SignedOut | SigningOut(_, _) | SignOutFailed(_, _) => Missing
  }
}

///|
/// What the screen does with a message before `reduce` sees it.
priv enum Browse {
  Handled(Model, Cmd)
  /// `msg`, or the opening intent a link stands for, goes on to `reduce`.
  Forward(Model, Msg)
}

///|
/// Keep the index mounted while the editor is in front.
fn with_browsing(model : Model, browsing : Browsing) -> Model {
  { ..model, index: model.index.shown(), screen: Browsing(browsing), }
}

///|
/// Only an explicit open can uncover the editor. Reconciliation after a
/// deletion may change the mounted document without leaving the index.
fn enter_editor(model : Model, command : Cmd) -> (Model, Cmd) {
  guard model.page is Editing(editing) else { return (model, command) }
  let position = match model.screen {
    Browsing({ position, .. }) | Writing(position) => position
    Embedded => return (model, command)
  }
  let named = editing.activation.id
  let history = match position {
    AtDocument(current) | OpeningLink(current) if current == named => none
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
/// Both commands emit UrlChanged. Only the first choice adds history.
fn Position::navigate(self : Self, href : String) -> Cmd {
  match self {
    AtIndex => @browser.push_document(href)
    OpeningLink(_) | AtDocument(_) => @browser.replace_document(href)
  }
}

///|
/// Navigation can supersede an open even when the mounted editor stays put.
fn Model::cancel_selection(self : Self) -> Self {
  let screen = match self.screen {
    Browsing({ position: OpeningLink(id), .. } as browsing) =>
      Screen::Browsing({ ..browsing, position: AtDocument(id), })
    Writing(OpeningLink(id)) => Writing(AtDocument(id))
    screen => screen
  }
  { ..self, screen, workspace: self.workspace.cancel_open(), }
}

///|
/// The index in front again after the Editor held `editing`'s document.
fn return_to_index(model : Model, editing : EditingDocument) -> Model {
  let seeds = index_seeds(model, editing)
  {
    ..model,
    screen: Browsing({ position: AtIndex, card_deletion: None, }),
    index: model.index.returned_from(seeds[:], key=editing.activation.id),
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
    (_, DocumentSelected(_)) =>
      Forward(model.navigated().cancel_selection(), msg)
    (Writing(AtDocument(_) | OpeningLink(_)), NotesRequested(back)) =>
      Handled(
        {
          ..model.navigated().cancel_selection(),
          screen: Writing(AtDocument(editing.activation.id)),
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
    DocumentSelected(id) => request_card(model, browsing, id)
    UrlRequested(Internal(url)) if index_route(url) is Some(CardFromIndex(id)) =>
      request_card(model, browsing, id)
    UrlRequested(Internal(url)) if index_route(url) is Some(NewFromIndex) =>
      Forward(model, CreateRequested)
    UrlRequested(Internal(url)) =>
      Handled(model, @nav.push_url("#" + url.fragment.unwrap_or("/")))
    UrlRequested(External(href)) => Handled(model, @nav.load(href))
    IndexDeleteRequested(id) =>
      Forward(
        with_browsing(model, { ..browsing, card_deletion: Some(id), }),
        DeleteRequested(id),
      )
    DeleteRequested(_) =>
      Forward(with_browsing(model, { ..browsing, card_deletion: None, }), msg)
    DeleteCancelled if browsing.card_deletion is Some(id) &&
      editing.deletion is DeleteConfirmation(_) =>
      Handled(
        with_browsing(
          { ..model, page: Editing({ ..editing, deletion: NoDeletion, }), },
          { ..browsing, card_deletion: None, },
        ),
        @browser.focus_after_render(@document_index.card_delete_dom_id(id)),
      )
    NotesRequested(_) => Handled(model, none)
    _ => Forward(model, msg)
  }
}

///|
fn request_card(model : Model, browsing : Browsing, id : DocumentId) -> Browse {
  if model.workspace.open_failed == Some(id) {
    Forward(model, RetryOpen(id))
  } else if model.workspace.opening_remote == Some(id) {
    Handled(model, none)
  } else {
    Handled(
      model.navigated().cancel_selection(),
      browsing.position.navigate(document_href(id)),
    )
  }
}

///|
/// Record the browser's destination even before a working copy exists.
fn accept_url(model : Model, url : @url.Url) -> Browse {
  let position = match index_route(url) {
    None => return Handled(model, none)
    Some(NewFromIndex) => return Handled(model, @nav.replace_url("#/"))
    Some(IndexPage) => Position::AtIndex
    Some(CardFromIndex(id)) => OpeningLink(id)
  }
  if model.screen is Writing(AtDocument(current)) &&
    position == OpeningLink(current) {
    return Handled(model, none)
  }
  let model = { ..model.navigated(), workspace: model.workspace.cancel_open(), }
  let next = match model.screen {
    Writing(_) if model.page is Editing(_) =>
      { ..model, screen: Writing(position), }
    Browsing(browsing) => with_browsing(model, { ..browsing, position, })
    _ => with_browsing(model, { position, card_deletion: None, })
  }
  Handled(next, none)
}

///|
fn settle_route(
  model : Model,
  emit : Emit[Msg],
  editor : MarkdownEditor,
) -> (Model, Cmd) {
  let id = match model.screen {
    Browsing({ position: OpeningLink(id), .. }) | Writing(OpeningLink(id)) => id
    _ => return (model, none)
  }
  guard model.page is Editing(editing) && !editing.composing else {
    return (model, none)
  }
  match resolve_route(model, id) {
    Pending => (model, none)
    Unavailable if model.screen is Browsing(_) => (model, none)
    Unavailable =>
      (
        with_browsing(model, { position: OpeningLink(id), card_deletion: None, }),
        none,
      )
    Missing =>
      (
        with_browsing({ ..model, workspace: model.workspace.cancel_open(), }, {
          position: AtIndex,
          card_deletion: None,
        }),
        @nav.replace_url("#/"),
      )
    Found if model.workspace.opening_remote is Some(_) ||
      model.workspace.open_failed is Some(_) => (model, none)
    Found =>
      if id == editing.activation.id {
        enter_editor(model, none)
      } else {
        select_document(model, id, emit, editor)
      }
  }
}

///|
fn settle_screen(model : Model) -> (Model, Cmd) {
  match (model.screen, model.page) {
    (Browsing(browsing), Editing(editing)) => {
      let seeds = index_seeds(model, editing)
      match browsing.card_deletion {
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
    (Writing(AtDocument(writing)), Editing(editing)) if writing !=
      editing.activation.id &&
      model.workspace.opening_remote is None => {
      let named = editing.activation.id
      (
        { ..model, screen: Writing(AtDocument(named)), },
        @browser.replace_document(document_href(named)),
      )
    }
    _ => (model, none)
  }
}
