///|
priv enum IndexRoute {
  IndexPage
  NewFromIndex
  CardFromIndex(DocumentId, AccountId?)
}

///|
fn parse_replica_route(rest : StringView) -> (DocumentId, AccountId)? {
  let mut slash = -1
  for i in 0..<rest.length() {
    if rest[i] == '/' {
      slash = i
      break
    }
  }
  guard slash > 0 else { return None }
  let mut acc_len = 0
  for i in 0..<slash {
    let ch = rest[i]
    guard ch is ('0'..<='9') else { return None }
    acc_len = acc_len * 10 + (ch.to_int() - '0'.to_int())
  }
  guard acc_len > 0 else { return None }
  let after_len = rest[slash + 1:]
  guard after_len.length() > acc_len + 4 else { return None }
  let acc_raw = after_len[0:acc_len].to_owned()
  let acc = AccountId::parse(acc_raw) catch { _ => return None }
  let tail = after_len[acc_len:]
  guard tail.strip_prefix("/36/") is Some(id_raw) else { return None }
  let id = DocumentId::parse(id_raw.to_owned()) catch { _ => return None }
  Some((id, acc))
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
        if raw.strip_prefix("source/36/") is Some(id_raw) {
          Some(CardFromIndex(DocumentId::parse(id_raw.to_owned()), None)) catch {
            _ => None
          }
        } else if raw.strip_prefix("replica/") is Some(rest) {
          parse_replica_route(rest).map(pair => {
            CardFromIndex(pair.0, Some(pair.1))
          })
        } else {
          Some(CardFromIndex(DocumentId::parse(raw.to_owned()), None)) catch {
            _ => None
          }
        }
      })
  }
}

///|
fn document_href(workspace : Workspace, id : DocumentId) -> String {
  match workspace.find(id) {
    Some(doc) if doc.account() is Some(acc) =>
      "#/d/replica/\{acc.value().length()}/\{acc.value()}/36/\{id}"
    None if workspace.is_remote_only(id) &&
      workspace.current_account() is Some(acc) =>
      "#/d/replica/\{acc.value().length()}/\{acc.value()}/36/\{id}"
    _ => "#/d/source/36/\{id}"
  }
}

///|
fn startup_screen(url : @url.Url?) -> Screen {
  let position = match url.bind(index_route) {
    Some(CardFromIndex(id, acc)) => Position::OpeningLink(id, acc)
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
  let remote_open = model.workspace.remote_open()
  let opening = match remote_open {
    Fetching(id) | Committing(id, _) => Some(id)
    Idle | Failed(_) => None
  }
  let failed = match remote_open {
    Failed(id) => Some(id)
    Idle | Fetching(_) | Committing(_, _) => None
  }
  listed_rows(model, editing).map(row => {
    let (changed_at, seed) = row
    let id = seed.docid()
    @document_index.Seed::{
      key: id,
      href: document_href(model.workspace, id),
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
fn resolve_route(
  model : Model,
  id : DocumentId,
  url_account : AccountId?,
) -> RouteResolution {
  guard url_account is Some(expected) else {
    return if model.workspace.is_listed(id) { Found } else { Missing }
  }
  if model.workspace.is_rechecking() {
    return Pending
  }
  match model.workspace.session() {
    Checking => return Pending
    SessionUnavailable => return Unavailable
    SignedIn(acc, _) if acc != expected => return Missing
    SignedOut | SigningOut(_, _) | SignOutFailed(_, _) => return Missing
    SignedIn(_, _) => ()
  }
  if model.workspace.is_listed(id) {
    return Found
  }
  match model.workspace.catalog_status() {
    Idle | Loading => Pending
    Ready => Missing
    Unavailable => Unavailable
  }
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
  let named = editing.activation.id
  let history = match position {
    AtDocument(current) | OpeningLink(current, _) if current == named => none
    _ => position.navigate(document_href(model.workspace, named))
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
    OpeningLink(_, _) | AtDocument(_) => @browser.replace_document(href)
  }
}

///|
fn Model::cancel_selection(self : Self) -> Self {
  let screen = match self.screen {
    Browsing({ position: OpeningLink(id, _), .. } as browsing) =>
      Screen::Browsing({ ..browsing, position: AtDocument(id), })
    Writing(OpeningLink(id, _)) => Writing(AtDocument(id))
    screen => screen
  }
  { ..self, screen, workspace: self.workspace.cancel_open(), }
}

///|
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
    (Writing(AtDocument(_) | OpeningLink(_, _)), NotesRequested(back)) =>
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
    DocumentSelected(id) => open_from_index(model, browsing, id)
    UrlRequested(Internal(url)) =>
      match index_route(url) {
        Some(CardFromIndex(id, _)) => open_from_index(model, browsing, id)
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
  if model.workspace.find(id) is Some(doc) &&
    model.workspace.is_visible(doc) &&
    !doc.is_deleting() &&
    !(model.workspace.remote_open() is Committing(cid, _) && cid == id) {
    return Forward(model.navigated().cancel_selection(), DocumentSelected(id))
  }
  request_card(model, browsing, id)
}

///|
fn request_card(model : Model, browsing : Browsing, id : DocumentId) -> Browse {
  match model.workspace.remote_open() {
    Failed(fid) if fid == id => Forward(model, RetryOpen(id))
    Fetching(oid) | Committing(oid, _) if oid == id => Handled(model, none)
    _ =>
      Handled(
        model.navigated().cancel_selection(),
        browsing.position.navigate(document_href(model.workspace, id)),
      )
  }
}

///|
fn accept_url(model : Model, url : @url.Url) -> Browse {
  let position = match index_route(url) {
    None => return Handled(model, none)
    Some(NewFromIndex) => return Handled(model, @nav.replace_url("#/"))
    Some(IndexPage) => Position::AtIndex
    Some(CardFromIndex(id, acc)) => OpeningLink(id, acc)
  }
  if model.screen is Writing(AtDocument(current)) &&
    position is OpeningLink(target, _) &&
    target == current {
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
  io : Array[@sync_core.IoEffect],
  remember_hint : (DocumentId) -> Cmd,
) -> (Model, Cmd) {
  let (id, url_account) = match model.screen {
    Browsing({ position: OpeningLink(id, acc), .. })
    | Writing(OpeningLink(id, acc)) => (id, acc)
    _ => return (model, none)
  }
  guard model.page is Editing(editing) && !editing.composing else {
    return (model, none)
  }
  match resolve_route(model, id, url_account) {
    Pending => (model, none)
    Unavailable if model.screen is Browsing(_) => (model, none)
    Unavailable =>
      (
        with_browsing(model, {
          position: OpeningLink(id, url_account),
          card_deletion: None,
        }),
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
    Found if !(model.workspace.remote_open() is Idle) => (model, none)
    Found =>
      if id == editing.activation.id {
        enter_editor(model, none)
      } else {
        select_document(model, id, emit, editor, io, remember_hint)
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
      !(model.workspace.remote_open() is (Fetching(_) | Committing(_, _))) => {
      let named = editing.activation.id
      (
        { ..model, screen: Writing(AtDocument(named)), },
        @browser.replace_document(document_href(model.workspace, named)),
      )
    }
    _ => (model, none)
  }
}
