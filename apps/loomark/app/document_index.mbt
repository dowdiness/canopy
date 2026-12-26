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
      opening: if model.place.waits_for() != Some(id) {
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
/// The index as the person finds it after an event.
fn settle_index(
  previous : Model,
  model : Model,
) -> @document_index.DocumentIndex[DocumentId] {
  match (model.place, model.page) {
    (Embedded(_), _) => model.index
    (Editor(_), _) => model.index.covered()
    (Index(waiting), Editing(editing)) => {
      let seeds = index_seeds(model, editing)
      if previous.place is Editor(_) && waiting is None {
        return model.index.returned_from(seeds[:], key=editing.id())
      }
      let index = model.index.shown()
      match deleted_here(previous, model) {
        Some(id) =>
          index.removed(seeds[:], key=id, announcement="Document deleted")
        None => index.listing(seeds[:])
      }
    }
    (Index(_), _) => model.index.shown()
  }
}

///|
/// The document whose deletion the person asked for here, once it is not listed
/// any more. The documents of an account that was left are not deleted.
fn deleted_here(previous : Model, model : Model) -> DocumentId? {
  for item in previous.workspace.visible_docs() {
    let was_asked_for = item.deleting ||
      previous.confirming.map_or(false, asked => asked.id == item.id)
    let is_deleted = !model.workspace.is_listed(item.id) &&
      model.workspace
      .find(item.id)
      .map_or(true, doc => model.workspace.is_visible(doc))
    if was_asked_for && is_deleted {
      return Some(item.id)
    }
  }
  None
}
