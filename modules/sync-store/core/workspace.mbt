///|
#derive(Eq, Debug)
pub struct Workspace {
  priv session : Session
  priv rechecking : Bool
  priv docs : Map[DocumentId, Doc]
  priv remote_catalog : Map[DocumentId, RemoteEntry]
  priv catalog_status : CatalogStatus
  priv remote_open : RemoteOpen
  /// Recovery documents by their original, until one write has stored both. It
  /// also stores the text of the cloud in place of the text that was typed here.
  priv recoveries : Map[DocumentId, DocumentId]
  priv next_req_id : Int32
  priv open_seq : Int32
}

///|
pub fn Workspace::empty() -> Workspace {
  {
    session: Checking,
    rechecking: false,
    docs: Map([]),
    remote_catalog: Map([]),
    catalog_status: Idle,
    remote_open: Idle,
    recoveries: Map([]),
    next_req_id: 1,
    open_seq: 0,
  }
}

///|
pub fn Workspace::session(self : Self) -> Session {
  self.session
}

///|
pub fn Workspace::is_rechecking(self : Self) -> Bool {
  self.rechecking
}

///|
pub fn Workspace::catalog_status(self : Self) -> CatalogStatus {
  self.catalog_status
}

///|
pub fn Workspace::remote_open(self : Self) -> RemoteOpen {
  self.remote_open
}

///|
fn Workspace::load_storage(
  self : Self,
  stored_docs : Array[StoredDoc],
  ids~ : IdGen,
) -> Transition {
  let docs = self.docs.copy()
  for stored in stored_docs {
    docs[stored.id] = Doc::from_stored(stored)
  }
  { ..self, docs, }.notice_revisions().advance_all(ids~)
}

///|
fn Workspace::opening_id(self : Self) -> DocumentId? {
  match self.remote_open {
    Fetching(id) | Committing({ id, .. }, _) => Some(id)
    Idle | Failed(_) => None
  }
}

///|
fn Workspace::is_opening(self : Self, id : DocumentId) -> Bool {
  self.opening_id() == Some(id)
}

///|
pub fn Workspace::current_account(self : Self) -> AccountId? {
  match self.session {
    SignedIn(account, _) => Some(account)
    _ => None
  }
}

///|
pub fn Workspace::find(self : Self, id : DocumentId) -> Doc? {
  self.docs.get(id)
}

///|
/// Iterate over all local documents in the workspace, including tombstones
/// and documents belonging to non-active accounts.
pub fn Workspace::docs(self : Self) -> Iter[Doc] {
  self.docs.values()
}

///|
/// Look up the latest discovered remote catalog entry for `id`, if any.
pub fn Workspace::remote_entry(self : Self, id : DocumentId) -> RemoteEntry? {
  self.remote_catalog.get(id)
}

///|
pub fn Workspace::is_visible(self : Self, doc : Doc) -> Bool {
  match doc.replica {
    None => true
    Some(rep) => self.current_account() == Some(rep.account)
  }
}

///|
pub fn Workspace::is_listed(self : Self, id : DocumentId) -> Bool {
  match self.docs.get(id) {
    Some(doc) => self.is_visible(doc) && !doc.is_tombstone()
    None =>
      match self.remote_catalog.get(id) {
        Some(Present(_, _, _, _, ..)) => self.current_account() is Some(_)
        _ => false
      }
  }
}

///|
pub fn Workspace::has_any_docs(self : Self) -> Bool {
  !self.docs.is_empty()
}

///|
pub fn Workspace::is_remote_only(self : Self, id : DocumentId) -> Bool {
  self.docs.get(id) is None &&
  self.current_account() is Some(_) &&
  self.remote_catalog.get(id) is Some(Present(_, _, _, _, ..))
}

///|
pub fn Workspace::local_durability(self : Self) -> LocalDurability {
  let mut saving = false
  for _, doc in self.docs {
    match doc.save_state() {
      SaveFailed => return Failed
      Dirty | Saving => saving = true
      Saved => ()
    }
  }
  if saving {
    Saving
  } else {
    Durable
  }
}

///|
pub fn Workspace::visible_docs(self : Self) -> Array[ListedDoc] {
  let rows : Array[(IndexKey, ListedDoc)] = []
  let seen : Map[DocumentId, Bool] = Map([])
  for id, doc in self.docs {
    if !self.is_visible(doc) {
      continue
    }
    seen[id] = true
    if doc.is_tombstone() {
      continue
    }
    rows.push(
      (
        IndexKey(doc.changed_at, id),
        {
          id,
          text: doc.text,
          changed_at: doc.changed_at,
          remote_only: false,
          deleting: doc.is_deleting(),
          save_failed: doc.save_state() is SaveFailed,
          sync_failed: doc.sync_phase() is Some(RetryWait | Paused(_)),
          update_available: doc.sync_phase() is Some(UpdateAvailable(_)),
          diverged: doc.sync_phase() is Some(Diverged(_)),
        },
      ),
    )
  }
  if self.current_account() is Some(_) {
    for id, entry in self.remote_catalog {
      if seen.contains(id) {
        continue
      }
      if entry is Present(_, _, preview, changed_at, ..) {
        rows.push(
          (
            IndexKey(changed_at, id),
            {
              id,
              text: preview,
              changed_at,
              remote_only: true,
              deleting: false,
              save_failed: false,
              sync_failed: false,
              update_available: false,
              diverged: false,
            },
          ),
        )
      }
    }
  }
  rows.sort_by((a, b) => Compare::compare(a.0, b.0))
  rows.map(r => r.1)
}

///|
fn Workspace::with_doc(self : Self, doc : Doc) -> Workspace {
  let docs = self.docs.copy()
  docs[doc.id] = doc
  { ..self, docs, }
}

///|
/// Copies the documents only if `update` changes one.
fn Workspace::update_docs(self : Workspace, update : (Doc) -> Doc) -> Workspace {
  let changed : Array[Doc] = []
  for _, doc in self.docs {
    let next = update(doc)
    if next != doc {
      changed.push(next)
    }
  }
  if changed.is_empty() {
    return self
  }
  let docs = self.docs.copy()
  for doc in changed {
    docs[doc.id] = doc
  }
  { ..self, docs, }
}

///|
/// Forget a document that neither this device nor the cloud has any more.
fn Workspace::without_doc(self : Self, id : DocumentId) -> Workspace {
  let docs = self.docs.copy()
  docs.remove(id)
  let recoveries = self.recoveries
    .iter()
    .filter(pair => pair.0 != id && pair.1 != id)
  {
    ..self.without_remote_entry(id),
    docs,
    recoveries: Map::from_iter(recoveries),
  }
}

///|
/// The recovery document and the original that are stored together with `id`.
fn Workspace::unsaved_recovery(self : Self, id : DocumentId) -> (Doc, Doc)? {
  for original_id, recovery_id in self.recoveries {
    if (original_id == id || recovery_id == id) &&
      self.docs.get(recovery_id) is Some(recovery) &&
      self.docs.get(original_id) is Some(original) {
      return Some((recovery, original))
    }
  }
  None
}

///|
fn Workspace::with_recovery(
  self : Self,
  original_id : DocumentId,
  recovery_id : DocumentId,
) -> Workspace {
  let recoveries = self.recoveries.copy()
  recoveries[original_id] = recovery_id
  { ..self, recoveries, }
}

///|
fn Workspace::without_recovery(
  self : Self,
  original_id : DocumentId,
) -> Workspace {
  let recoveries = self.recoveries.copy()
  recoveries.remove(original_id)
  { ..self, recoveries, }
}

///|
fn Workspace::without_remote_entry(self : Self, id : DocumentId) -> Workspace {
  if !self.remote_catalog.contains(id) {
    return self
  }
  let catalog = self.remote_catalog.copy()
  catalog.remove(id)
  { ..self, remote_catalog: catalog, }
}
