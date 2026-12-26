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
      opening: seed.opening(),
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
      model.index.shown().listing(seeds[:])
    }
    (Index(_), _) => model.index.shown()
  }
}

///|
/// Tell the person that a document of the index is deleted, and leave the focus
/// where its card was.
fn Model::with_deleted_card(self : Self, id : DocumentId) -> Self {
  guard self.place is Index(_) && self.page is Editing(editing) else {
    return self
  }
  let index = self.index.removed(
    index_seeds(self, editing)[:],
    key=id,
    announcement="Document deleted",
  )
  { ..self, index, }
}
