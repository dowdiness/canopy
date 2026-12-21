///|
#derive(Eq, Debug)
pub struct Workspace {
  session : Session
  rechecking : Bool
  docs : Map[DocumentId, Doc]
  remote_catalog : Map[DocumentId, RemoteEntry]
  catalog_status : CatalogStatus
  remote_open : RemoteOpen
  editing_hint : DocumentId?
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
    editing_hint: None,
    next_req_id: 1,
    open_seq: 0,
  }
}

///|
pub fn Workspace::load_storage(
  self : Self,
  stored : StoredWorkspace,
) -> (Workspace, Array[Effect]) {
  let docs = self.docs.copy()
  for doc in stored.docs {
    docs[doc.id] = doc
  }
  let mut state = { ..self, docs, editing_hint: stored.editing_hint, }
  let effects : Array[Effect] = []
  if state.current_account() is Some(acc) {
    for doc in stored.docs {
      if doc.account == Some(acc) {
        let (next, eff) = state.maybe_deliver(doc)
        state = next
        effects.append(eff)
        if !doc.deleting &&
          state.remote_catalog.get(doc.id) is Some(entry) &&
          !(doc.sync is Pending(_, _, _)) {
          let local_rev = sync_base_revision(doc.sync).map_or(0.0, r => {
            r.value()
          })
          if entry.revision().value() > local_rev {
            effects.push(FetchRemote(acc, doc.id))
          }
        }
      }
    }
  }
  (state, effects)
}

///|
pub fn Workspace::open_generation(self : Self) -> Int32 {
  self.open_seq
}

///|
pub fn Workspace::opening_id(self : Self) -> DocumentId? {
  match self.remote_open {
    Fetching(id) | Committing(id, _) => Some(id)
    Idle | Failed(_) => None
  }
}

///|
pub fn Workspace::failed_open_id(self : Self) -> DocumentId? {
  match self.remote_open {
    Failed(id) => Some(id)
    Idle | Fetching(_) | Committing(_, _) => None
  }
}

///|
pub fn Workspace::is_opening(self : Self, id : DocumentId) -> Bool {
  self.opening_id() == Some(id)
}

///|
pub fn Workspace::is_committing(self : Self, id : DocumentId) -> Bool {
  self.remote_open is Committing(cid, _) && cid == id
}

///|
pub fn Workspace::committing_open(self : Self) -> (DocumentId, Int32)? {
  match self.remote_open {
    Committing(id, req_id) => Some((id, req_id))
    Idle | Fetching(_) | Failed(_) => None
  }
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
pub fn Workspace::is_visible(self : Self, doc : Doc) -> Bool {
  match doc.account {
    None => true
    Some(acc) => self.current_account() == Some(acc)
  }
}

///|
fn Doc::is_deleted_locally(self : Self) -> Bool {
  self.deleting &&
  (
    self.save is Saved ||
    self.sync is Pending(_, _, _) ||
    self.sync is Failed(_, _, _, _)
  )
}

///|
pub fn Workspace::is_listed(self : Self, id : DocumentId) -> Bool {
  match self.docs.get(id) {
    Some(doc) =>
      self.is_visible(doc) && !doc.ephemeral && !doc.is_deleted_locally()
    None =>
      match self.remote_catalog.get(id) {
        Some(Present(_, _, _, _)) => self.current_account() is Some(_)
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
  self.remote_catalog.get(id) is Some(Present(_, _, _, _))
}

///|
pub fn Workspace::local_durability(self : Self) -> LocalDurability {
  let mut saving = false
  for _, doc in self.docs {
    if doc.ephemeral {
      continue
    }
    match doc.save {
      SaveFailed => return Failed
      Dirty | Saving(_) => saving = true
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
    if !self.is_visible(doc) || doc.ephemeral || self.is_committing(id) {
      continue
    }
    seen[id] = true
    if doc.is_deleted_locally() {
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
          deleting: doc.deleting,
          save_failed: doc.save is SaveFailed,
          sync_failed: doc.sync is Failed(_, _, _, _),
          update_available: doc.sync is UpdateAvailable(_, _),
          diverged: doc.sync is Diverged(_, _),
        },
      ),
    )
  }
  if self.current_account() is Some(_) {
    for id, entry in self.remote_catalog {
      if seen.contains(id) {
        continue
      }
      if entry is Present(_, _, preview, changed_at) {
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
pub fn Workspace::initial_doc(self : Self) -> DocumentId? {
  if self.editing_hint is Some(id) &&
    self.docs.get(id) is Some(doc) &&
    self.is_visible(doc) {
    return Some(id)
  }
  self.next_local_doc(None)
}

///|
pub fn Workspace::next_local_doc(
  self : Self,
  excluding : DocumentId?,
) -> DocumentId? {
  let candidates : Array[(IndexKey, DocumentId)] = []
  for id, doc in self.docs {
    if excluding == Some(id) || !self.is_visible(doc) || doc.deleting {
      continue
    }
    candidates.push((IndexKey(doc.changed_at, id), id))
  }
  if candidates.is_empty() {
    return None
  }
  candidates.sort_by_key(item => item.0)
  Some(candidates[0].1)
}

///|
fn Workspace::with_doc(self : Self, doc : Doc) -> Workspace {
  let docs = self.docs.copy()
  docs[doc.id] = doc
  { ..self, docs, }
}

///|
fn Workspace::without_doc(self : Self, id : DocumentId) -> Workspace {
  let docs = self.docs.copy()
  docs.remove(id)
  { ..self, docs, }
}
