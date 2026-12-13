// The Document index as the app hosts it: its cards are the Recent documents
// entries, and choosing one is a Document switch in the Editor behind it.

///|
/// What a URL fragment names, parsed once. Any other fragment, such as a
/// heading anchor followed in Preview, names nothing and leaves the screen.
priv enum IndexRoute {
  /// The Document index itself: no fragment, or `#/`.
  IndexPage
  NewFromIndex
  /// The document whose key the fragment holds.
  CardFromIndex(@documents.Key)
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
    @documents.Key::parse(path.exact_view(start=3).to_owned()).map(key => {
      CardFromIndex(key)
    })
  } else {
    None
  }
}

///|
fn document_href(key : @documents.Key) -> String {
  "#/d/\{key}"
}

///|
/// The screen Loomark starts on: the document a startup URL names, otherwise
/// the Document index.
fn startup_screen(url : @url.Url?) -> Screen {
  let position = match url.bind(index_route) {
    Some(CardFromIndex(key)) => Position::OpeningLink(key)
    _ => AtIndex
  }
  Browsing({ position, card_deletion: None, })
}

///|
/// An index with nothing listed yet.
fn empty_index() -> @document_index.DocumentIndex[@documents.Key] {
  @document_index.DocumentIndex([][:], new_href="#/new")
}

///|
/// The Recent documents entries, with documents being deleted kept in place.
fn listed_documents(
  model : Model,
  editing : EditingDocument,
) -> Array[
  (@source_repository.IndexKey, @recent_documents.Seed[@documents.Key]),
] {
  let remote = remote_document_seeds(remote_documents(model))
  listed_rows(editing, remote)
}

///|
/// Only the protocol knows which card owns a read or persistence retry.
fn selected_card(model : Model) -> (@documents.Key, Msg?)? {
  guard model.sync().selection() is Some({ account, document_id, .. }) else {
    return None
  }
  let key = @documents.Key::replica(account, document_id)
  match selection_activity(model) {
    Retryable(action) => Some((key, Some(RetrySelection(action))))
    Working if model.replication.status(account, document_id) is Retryable(_, _) =>
      Some((key, Some(DocumentSelected(key))))
    Working | Idle => Some((key, None))
  }
}

///|
/// Every document as the Document index lists it, most recently changed
/// first.
fn index_seeds(
  model : Model,
  editing : EditingDocument,
) -> Array[@document_index.Seed[@documents.Key]] {
  let selected = selected_card(model)
  listed_documents(model, editing).map(row => {
    let (@source_repository.IndexKey(changed_at, _), seed) = row
    let key = seed.docid()
    @document_index.Seed::{
      key,
      href: document_href(key),
      text: seed.source(),
      changed_at: changed_at.value(),
      status: seed.status(),
      deletion: seed.deletion(),
      opening: if selected is Some((card, retry)) && card == key {
        if retry is Some(_) {
          Retryable
        } else {
          Loading
        }
      } else {
        Idle
      },
    }
  })
}

///|
fn is_listed(
  model : Model,
  editing : EditingDocument,
  key : @documents.Key,
) -> Bool {
  let in_catalog = key is Replica(account, id) &&
    model.sync().session() is Current(current, _) &&
    current == account &&
    model.sync().remote_entry(id) is Some(Present(_, _, _, _))
  editing.documents.is_listed(key, in_catalog~)
}

///|
priv enum RouteResolution {
  Found
  Pending
  Missing
  Unavailable
}

///|
/// A matching saved Replica needs identity confirmation, not a catalog fetch.
/// A failed lookup tells us nothing about a remote-only document's existence.
fn resolve_route(
  model : Model,
  editing : EditingDocument,
  key : @documents.Key,
) -> RouteResolution {
  guard key is Replica(account, id) else {
    return if is_listed(model, editing, key) { Found } else { Missing }
  }
  let sync = model.sync()
  match sync.session() {
    Resolving(_) => Pending
    SessionUnavailable => Unavailable
    Current(current, _) if current == account =>
      if is_listed(model, editing, key) {
        Found
      } else if sync.remote_entry(id) is Some(Deleted(_, _)) {
        Missing
      } else if sync.discovering() {
        Pending
      } else {
        match sync.observation() {
          Observed => Missing
          Unknown => Pending
          Unavailable => Unavailable
        }
      }
    Current(_, _) | NoAccount | Revoking(_) | LogoutUnconfirmed(_) => Missing
  }
}

///|
/// What the screen does with a message before `reduce` sees it.
priv enum Browse {
  Handled(Model, @rabbita.Cmd)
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
fn enter_editor(model : Model, command : @rabbita.Cmd) -> (Model, @rabbita.Cmd) {
  guard model.page is Editing(editing) else { return (model, command) }
  let position = match model.screen {
    Browsing({ position, .. }) | Writing(position) => position
    Embedded => return (model, command)
  }
  let named = editing.activation.key
  let history = match position {
    AtDocument(current) | OpeningLink(current) if current == named => @cmd.none
    _ => position.navigate(document_href(named))
  }
  (
    {
      ..model,
      index: model.index.covered(),
      screen: Writing(AtDocument(named)),
    },
    @cmd.batch([command, history]),
  )
}

///|
/// Both commands emit UrlChanged. Only the first choice adds history.
fn Position::navigate(self : Self, href : String) -> @rabbita.Cmd {
  match self {
    AtIndex => @browser.push_document(href)
    OpeningLink(_) | AtDocument(_) => @browser.replace_document(href)
  }
}

///|
/// Navigation can supersede an open even when the mounted editor stays put.
fn Model::cancel_selection(self : Self) -> Self {
  let screen = match self.screen {
    Browsing({ position: OpeningLink(key), .. } as browsing) =>
      Screen::Browsing({ ..browsing, position: AtDocument(key), })
    Writing(OpeningLink(key)) => Writing(AtDocument(key))
    screen => screen
  }
  { ..self, screen, replication: self.replication.cancel_selection(), }
}

///|
/// The index in front again after the Editor held `editing`'s document.
fn return_to_index(model : Model, editing : EditingDocument) -> Model {
  let model = with_browsing(model, { position: AtIndex, card_deletion: None, })
  let seeds = index_seeds(model, editing)
  {
    ..model,
    index: model.index.returned_from(seeds[:], key=editing.activation.key),
  }
}

///|
fn browse(model : Model, msg : Msg, emit : @rabbita.Emit[Msg]) -> Browse {
  if msg is IndexMsg(event) {
    let (index, command) = model.index.update(
      event,
      on_new=if model.screen is Browsing(_) {
        emit(CreateRequested)
      } else {
        @cmd.none
      },
    )
    return Handled({ ..model, index, }, command)
  }
  if msg is UrlChanged(url) && !(model.screen is Embedded) {
    return accept_url(model, url)
  }
  guard model.page is Editing(editing) else { return Forward(model, msg) }
  match (model.screen, msg) {
    (Browsing(browsing), msg) => browse_index(model, browsing, editing, msg)
    (_, DocumentSelected(_)) =>
      Forward(model.navigated().cancel_selection(), msg)
    // Traversal is asynchronous. A file read can finish before popstate.
    (Writing(AtDocument(_) | OpeningLink(_)), NotesRequested(back)) =>
      Handled(
        {
          ..model.navigated().cancel_selection(),
          screen: Writing(AtDocument(editing.activation.key)),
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
    ) => Handled(model, @cmd.none)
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
    DocumentSelected(key) => request_card(model, browsing, key)
    UrlRequested(Internal(url)) if index_route(url) is Some(CardFromIndex(key)) =>
      request_card(model, browsing, key)
    UrlRequested(Internal(url)) if index_route(url) is Some(NewFromIndex) =>
      Forward(model, CreateRequested)
    UrlRequested(Internal(url)) =>
      Handled(model, @nav.push_url("#" + url.fragment.unwrap_or("/")))
    UrlRequested(External(href)) => Handled(model, @nav.load(href))
    IndexDeleteRequested(key) =>
      Forward(
        with_browsing(model, { ..browsing, card_deletion: Some(key), }),
        DeleteRequested(key),
      )
    DeleteRequested(_) =>
      Forward(with_browsing(model, { ..browsing, card_deletion: None, }), msg)
    // Cancelling returns focus to the card's trash button, which asked.
    DeleteCancelled if browsing.card_deletion is Some(key) &&
      editing.deletion is DeleteConfirmation(_) =>
      Handled(
        with_browsing(
          { ..model, page: Editing({ ..editing, deletion: NoDeletion, }), },
          { ..browsing, card_deletion: None, },
        ),
        @browser.focus_after_render(@document_index.card_delete_dom_id(key)),
      )
    NotesRequested(_) => Handled(model, @cmd.none)
    _ => Forward(model, msg)
  }
}

///|
fn request_card(
  model : Model,
  browsing : Browsing,
  key : @documents.Key,
) -> Browse {
  if selected_card(model) is Some((selected, retry)) && selected == key {
    match retry {
      Some(message) => Forward(model, message)
      None => Handled(model, @cmd.none)
    }
  } else {
    Handled(
      model.navigated().cancel_selection(),
      browsing.position.navigate(document_href(key)),
    )
  }
}

///|
/// Record the browser's destination even before a working copy exists.
fn accept_url(model : Model, url : @url.Url) -> Browse {
  let position = match index_route(url) {
    None => return Handled(model, @cmd.none)
    Some(NewFromIndex) => return Handled(model, @nav.replace_url("#/"))
    Some(IndexPage) => Position::AtIndex
    Some(CardFromIndex(key)) => OpeningLink(key)
  }
  // Our own push/replace also emits UrlChanged. Do not interrupt imports.
  if model.screen is Writing(AtDocument(current)) &&
    position == OpeningLink(current) {
    return Handled(model, @cmd.none)
  }
  let model = {
    ..model.navigated(),
    replication: model.replication.cancel_selection(),
  }
  let next = match model.screen {
    Writing(_) if model.page is Editing(_) =>
      { ..model, screen: Writing(position), }
    Browsing(browsing) => with_browsing(model, { ..browsing, position, })
    _ => with_browsing(model, { position, card_deletion: None, })
  }
  Handled(next, @cmd.none)
}

///|
/// A link is fulfilled only when its editor is visible. While a selection
/// exists, the protocol alone owns its GET, durability and explicit retries.
fn settle_route(
  model : Model,
  emit : @rabbita.Emit[Msg],
  editor : @editor.MarkdownEditor,
) -> (Model, @rabbita.Cmd) {
  let key = match model.screen {
    Browsing({ position: OpeningLink(key), .. }) | Writing(OpeningLink(key)) =>
      key
    _ => return (model, @cmd.none)
  }
  guard model.page is Editing(editing) &&
    !editing.documents.is_composing(editing.activation.key) else {
    return (model, @cmd.none)
  }
  match resolve_route(model, editing, key) {
    Pending => (model, @cmd.none)
    Unavailable if model.screen is Browsing(_) => (model, @cmd.none)
    Unavailable =>
      (
        with_browsing(model, {
          position: OpeningLink(key),
          card_deletion: None,
        }),
        @cmd.none,
      )
    Missing =>
      (
        with_browsing(
          { ..model, replication: model.replication.cancel_selection(), },
          { position: AtIndex, card_deletion: None, },
        ),
        @nav.replace_url("#/"),
      )
    Found if model.sync().has_selection() => (model, @cmd.none)
    Found =>
      if key == editing.activation.key {
        enter_editor(model, @cmd.none)
      } else {
        select_document(model, key, emit, editor)
      }
  }
}

///|
fn settle_screen(model : Model) -> (Model, @rabbita.Cmd) {
  match (model.screen, model.page) {
    (Browsing(browsing), Editing(editing)) => {
      let seeds = index_seeds(model, editing)
      match browsing.card_deletion {
        // The document deleted from its card is gone; focus takes its place.
        Some(key) if !seeds.iter().any(seed => seed.key == key) => {
          let (index, command) = model.index.removed(
            seeds[:],
            key~,
            announcement="Document deleted",
          )
          (
            with_browsing({ ..model, index, }, {
              ..browsing,
              card_deletion: None,
            }),
            command,
          )
        }
        _ => ({ ..model, index: model.index.listing(seeds[:]), }, @cmd.none)
      }
    }
    (Writing(AtIndex), Editing(editing)) if !editing.documents.is_composing(
        editing.activation.key,
      ) => (return_to_index(model, editing), @cmd.none)
    (Writing(AtDocument(writing)), Editing(editing)) if writing !=
      editing.activation.key &&
      !model.sync().has_selection() => {
      let named = editing.activation.key
      (
        { ..model, screen: Writing(AtDocument(named)), },
        @browser.replace_document(document_href(named)),
      )
    }
    _ => (model, @cmd.none)
  }
}
