///|
#derive(Eq, Debug)
priv struct PendingFork {
  original_id : DocumentId
  recovery_id : DocumentId
  in_flight : Int32?
}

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
  priv pending_forks : Array[PendingFork]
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
    pending_forks: [],
    next_req_id: 1,
    open_seq: 0,
  }
}

///|
pub fn Workspace::load_storage(
  self : Self,
  stored : StoredWorkspace,
  ids~ : IdGen,
) -> Transition {
  let docs = self.docs.copy()
  for doc in stored.docs {
    docs[doc.id] = doc
  }
  let mut state = { ..self, docs, editing_hint: stored.editing_hint, }
  let io : Array[IoEffect] = []
  let events : Array[Event] = []
  if state.current_account() is Some(acc) {
    for doc in stored.docs {
      if doc.replica is Some(rep) && rep.account == acc {
        let tr = state.maybe_deliver(doc, ids~)
        state = tr.workspace
        io.append(tr.io)
        events.append(tr.events)
        if doc.lifecycle is Live &&
          state.remote_catalog.get(doc.id) is Some(entry) &&
          !(rep.phase is (Staging(_) | Sending(_))) {
          let local_rev = rep.baseline.revision().map_or(0.0, r => r.value())
          if entry.revision().value() > local_rev {
            let open_gen = if state.is_opening(doc.id) {
              Some(state.open_seq)
            } else {
              None
            }
            io.push(FetchRemote(acc, doc.id, open_gen))
          }
        }
      }
    }
  }
  { workspace: state, io, events, }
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
  match doc.replica {
    None => true
    Some(rep) => self.current_account() == Some(rep.account)
  }
}

///|
pub fn Workspace::is_listed(self : Self, id : DocumentId) -> Bool {
  match self.docs.get(id) {
    Some(doc) => self.is_visible(doc) && doc.lifecycle is (Live | DeletingLocal)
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
    if doc.lifecycle is Draft {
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
    if !self.is_visible(doc) || doc.lifecycle is Draft || self.is_committing(id) {
      continue
    }
    seen[id] = true
    if doc.lifecycle is Tombstone {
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
          deleting: doc.lifecycle is DeletingLocal,
          save_failed: doc.save is SaveFailed,
          sync_failed: doc.sync_phase() is Some(RetryWait(_) | Paused(_)),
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
    self.is_visible(doc) &&
    !doc.is_deleting() {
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
    if excluding == Some(id) || !self.is_visible(doc) || doc.is_deleting() {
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
  let pending_forks = self.pending_forks.filter(f => {
    f.original_id != id && f.recovery_id != id
  })
  { ..self, docs, pending_forks, }
}

///|
fn Workspace::pending_fork_for(self : Self, id : DocumentId) -> PendingFork? {
  for fork in self.pending_forks {
    if fork.original_id == id || fork.recovery_id == id {
      return Some(fork)
    }
  }
  None
}

///|
fn Workspace::find_pending_fork(
  self : Self,
  original_id : DocumentId,
  recovery_id : DocumentId,
) -> PendingFork? {
  for fork in self.pending_forks {
    if fork.original_id == original_id && fork.recovery_id == recovery_id {
      return Some(fork)
    }
  }
  None
}

///|
fn Workspace::with_pending_fork(self : Self, fork : PendingFork) -> Workspace {
  let pending_forks = self.pending_forks.filter(f => {
    f.original_id != fork.original_id &&
    f.recovery_id != fork.recovery_id &&
    f.original_id != fork.recovery_id &&
    f.recovery_id != fork.original_id
  })
  pending_forks.push(fork)
  { ..self, pending_forks, }
}

///|
fn Workspace::without_pending_fork(
  self : Self,
  original_id : DocumentId,
  recovery_id : DocumentId,
) -> Workspace {
  let pending_forks = self.pending_forks.filter(f => {
    !(f.original_id == original_id && f.recovery_id == recovery_id)
  })
  { ..self, pending_forks, }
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
