///|
#derive(Eq, Debug)
pub struct Workspace {
  priv session : Session
  /// The number of the question who is signed in, until its answer.
  priv checking : Int32?
  /// Every document that is known, also those that only the cloud has and those
  /// that were deleted there.
  priv docs : @hashmap.HashMap[DocumentId, Doc]
  priv catalog_status : CatalogStatus
  /// The document that the person waits for. It is not theirs until it is stored.
  priv opening : DocumentId?
  /// For the next request, timer or account check.
  priv next_number : Int32
}

///|
pub fn Workspace::empty() -> Workspace {
  {
    session: Checking,
    checking: None,
    docs: @hashmap.HashMap([]),
    catalog_status: Idle,
    opening: None,
    next_number: 1,
  }
}

///|
pub fn Workspace::session(self : Self) -> Session {
  self.session
}

///|
pub fn Workspace::is_rechecking(self : Self) -> Bool {
  self.checking is Some(_) && self.session is SignedIn(_, _)
}

///|
pub fn Workspace::catalog_status(self : Self) -> CatalogStatus {
  self.catalog_status
}

///|
pub fn Workspace::current_account(self : Self) -> AccountId? {
  match self.session {
    SignedIn(account, _) => Some(account)
    _ => None
  }
}

///|
pub fn Workspace::opening(self : Self) -> OpeningState {
  guard self.opening is Some(id) else { return NotOpening }
  let { writing, asking, .. } = self.doc(id)
  if writing is Failed(_) || asking is Failed(_) {
    OpenFailed(id)
  } else {
    Opening(id)
  }
}

///|
fn Workspace::doc(self : Workspace, id : DocumentId) -> Doc {
  self.docs.get(id).unwrap_or_else(() => Doc::unknown(id))
}

///|
fn Workspace::with_doc(self : Workspace, doc : Doc) -> Workspace {
  let is_known = doc
    is ({ wanted: Some(_), .. }
    | { stored: Some(_), .. }
    | { writing: Running(_), .. }
    | { cloud: Listed(_, _, _) | Read(Present(_, _, _, ..) | Deleted(_)), .. })
  {
    ..self,
    docs: if is_known || self.opening == Some(doc.id) {
      self.docs.insert(doc.id, doc)
    } else {
      self.docs.remove(doc.id)
    },
  }
}

///|
/// Whether the person has the document here, not only in the list.
fn Workspace::is_here(self : Workspace, doc : Doc) -> Bool {
  doc.wanted is Some(_) && self.opening != Some(doc.id)
}

///|
pub fn Workspace::find(self : Self, id : DocumentId) -> Doc? {
  self.docs.get(id).filter(doc => self.is_here(doc))
}

///|
/// All documents that the person has here, including tombstones and documents of
/// accounts that are not signed in.
pub fn Workspace::docs(self : Self) -> Iter[Doc] {
  self.docs.values().filter(doc => self.is_here(doc))
}

///|
/// Whether the ID is taken, here or in the cloud.
pub fn Workspace::contains_id(self : Self, id : DocumentId) -> Bool {
  self.docs.contains(id)
}

///|
pub fn Workspace::is_visible(self : Self, doc : Doc) -> Bool {
  doc.account() is None || doc.account() == self.current_account()
}

///|
fn Workspace::is_remote_only_doc(self : Workspace, doc : Doc) -> Bool {
  !self.is_here(doc) &&
  self.current_account() is Some(_) &&
  doc.cloud is (Listed(_, _, _) | Read(Present(_, _, _, ..)))
}

///|
pub fn Workspace::is_remote_only(self : Self, id : DocumentId) -> Bool {
  self.docs.get(id) is Some(doc) && self.is_remote_only_doc(doc)
}

///|
fn Workspace::shows(self : Workspace, doc : Doc) -> Bool {
  self.is_remote_only_doc(doc) ||
  (self.is_here(doc) && self.is_visible(doc) && !doc.is_tombstone())
}

///|
pub fn Workspace::is_listed(self : Self, id : DocumentId) -> Bool {
  self.docs.get(id) is Some(doc) && self.shows(doc)
}

///|
pub fn Workspace::visible_docs(self : Self) -> Array[ListedDoc] {
  let rows : Array[(IndexKey, ListedDoc)] = []
  for doc in self.docs.values() {
    guard self.shows(doc) && doc.content() is Some((text, changed_at)) else {
      continue
    }
    let remote_only = !self.is_here(doc)
    rows.push(
      (
        IndexKey(changed_at, doc.id),
        {
          id: doc.id,
          text,
          changed_at,
          remote_only,
          deleting: doc.is_deleting(),
          saved: remote_only || self.save_state(doc) is Saved,
        },
      ),
    )
  }
  rows.sort_by((a, b) => Compare::compare(a.0, b.0))
  rows.map(row => row.1)
}

///|
/// A document that waits for its recovery document is stored as far as that one.
pub fn Workspace::save_state(self : Self, doc : Doc) -> SaveState {
  if self.unsaved_recovery(doc.id) is Some(recovery) {
    return self.save_state(self.doc(recovery))
  }
  let record = doc.to_store()
  if doc.writing is Running(_) {
    Saving
  } else if doc.stored == record {
    Saved
  } else if doc.writing == Failed(record) {
    SaveFailed
  } else {
    Dirty
  }
}

///|
pub fn Workspace::local_durability(self : Self) -> LocalDurability {
  let states = self.docs().map(doc => self.save_state(doc)).collect()
  if states.contains(SaveFailed) {
    Failed
  } else if states.all(state => state is Saved) {
    Durable
  } else {
    Saving
  }
}
