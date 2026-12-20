///|
#derive(Eq, Debug)
pub struct Workspace {
  session : Session
  rechecking : Bool
  docs : Map[DocumentId, Doc]
  remote_catalog : Map[DocumentId, RemoteEntry]
  catalog_status : CatalogStatus
  opening_remote : DocumentId?
  opening_commit : (DocumentId, Int32)?
  open_failed : DocumentId?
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
    opening_remote: None,
    opening_commit: None,
    open_failed: None,
    editing_hint: None,
    next_req_id: 1,
    open_seq: 0,
  }
}

///|
pub fn Workspace::from_storage(stored : StoredWorkspace) -> Workspace {
  let docs : Map[DocumentId, Doc] = Map([])
  for doc in stored.docs {
    docs[doc.id] = doc
  }
  {
    session: Checking,
    rechecking: false,
    docs,
    remote_catalog: Map([]),
    catalog_status: Idle,
    opening_remote: None,
    opening_commit: None,
    open_failed: None,
    editing_hint: stored.editing_hint,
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
pub fn Workspace::is_listed(self : Self, id : DocumentId) -> Bool {
  match self.docs.get(id) {
    Some(doc) => self.is_visible(doc) && !doc.ephemeral
    None =>
      match self.remote_catalog.get(id) {
        Some(Present(_, _, _, _)) => self.current_account() is Some(_)
        _ => false
      }
  }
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
    if !self.is_visible(doc) ||
      doc.ephemeral ||
      (self.opening_commit is Some((cid, _)) && cid == id) {
      continue
    }
    seen[id] = true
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

///|
fn sync_base_revision(sync : SyncState) -> SavedRevision? {
  match sync {
    Local => None
    Synced(rev, _) => Some(rev)
    Pending(rev, _, _)
    | UpdateAvailable(rev, _)
    | Diverged(rev, _)
    | Failed(rev, _, _, _) => rev
  }
}

///|
fn synced_text_of(sync : SyncState) -> String? {
  match sync {
    Synced(_, t) => Some(t)
    Pending(_, t, _) | Failed(_, t, _, _) => t
    Local | UpdateAvailable(_, _) | Diverged(_, _) => None
  }
}

///|
/// Start a sync delivery for `doc` if it is linked to the active account,
/// saved locally, and needs to send a Save or Delete.
fn Workspace::maybe_deliver(
  self : Self,
  doc : Doc,
) -> (Workspace, Array[Effect]) {
  guard doc.account is Some(acc) && self.current_account() == Some(acc) else {
    return (self, [])
  }
  guard !doc.ephemeral && doc.save is Saved else { return (self, []) }
  if doc.deleting {
    match doc.sync {
      Pending(_, _, _) => return (self, [])
      _ =>
        match sync_base_revision(doc.sync) {
          None => return (self, [])
          Some(rev) => {
            let op : PendingOp = {
              id: OperationId::generate(),
              base_revision: rev.value(),
              content: Delete,
            }
            let next = { ..doc, sync: Pending(Some(rev), None, op), }
            return (self.with_doc(next), [Deliver(acc, doc.id, op)])
          }
        }
    }
  }
  let needs_push = match doc.sync {
    Local => true
    Synced(_, t) => t != doc.text
    Pending(_, _, _)
    | UpdateAvailable(_, _)
    | Diverged(_, _)
    | Failed(_, _, _, _) => false
  }
  if !needs_push {
    return (self, [])
  }
  let base_rev = sync_base_revision(doc.sync)
  let op : PendingOp = {
    id: OperationId::generate(),
    base_revision: base_rev.map_or(0.0, r => r.value()),
    content: Save(doc.text, doc.changed_at),
  }
  let next = { ..doc, sync: Pending(base_rev, synced_text_of(doc.sync), op), }
  (self.with_doc(next), [Deliver(acc, doc.id, op)])
}

///|
/// Persist a document to IndexedDB immediately.
fn Workspace::persist_doc(self : Self, doc : Doc) -> (Workspace, Array[Effect]) {
  let req_id = self.next_req_id
  let next_doc = { ..doc, ephemeral: false, save: Saving(req_id), }
  let next = { ..self.with_doc(next_doc), next_req_id: req_id + 1, }
  (next, [SaveDoc(req_id, next_doc)])
}

///|
pub fn Workspace::create(
  self : Self,
  id : DocumentId,
  now : ChangeTime,
) -> Workspace {
  let doc : Doc = {
    id,
    text: "",
    saved_text: None,
    changed_at: now,
    account: None,
    sync: Local,
    save: Saved,
    deleting: false,
    ephemeral: true,
    edit_seq: 0,
  }
  self.with_doc(doc)
}

///|
pub fn Workspace::import_doc(
  self : Self,
  id : DocumentId,
  text : String,
  now : ChangeTime,
) -> (Workspace, Array[Effect]) {
  let doc : Doc = {
    id,
    text,
    saved_text: None,
    changed_at: now,
    account: None,
    sync: Local,
    save: Dirty,
    deleting: false,
    ephemeral: false,
    edit_seq: 0,
  }
  self.persist_doc(doc)
}

///|
pub fn Workspace::edit(
  self : Self,
  id : DocumentId,
  text : String,
  now : ChangeTime,
) -> (Workspace, Array[Effect]) {
  guard self.docs.get(id) is Some(doc) && !doc.deleting else {
    return (self, [])
  }
  if doc.text == text {
    return (self, [])
  }
  let sync = match doc.sync {
    UpdateAvailable(rev, remote) => Diverged(rev, remote)
    Failed(Some(rev), Some(prev), _, _) => Synced(rev, prev)
    Failed(_, _, _, _) => Local
    other => other
  }
  if doc.saved_text == Some(text) &&
    (doc.save is Dirty || doc.save is SaveFailed) {
    let next_doc = {
      ..doc,
      text,
      changed_at: now,
      sync,
      save: Saved,
      ephemeral: false,
      edit_seq: doc.edit_seq + 1,
    }
    return (self.with_doc(next_doc), [])
  }
  let next_doc = {
    ..doc,
    text,
    changed_at: now,
    sync,
    save: Dirty,
    ephemeral: false,
    edit_seq: doc.edit_seq + 1,
  }
  (self.with_doc(next_doc), [ScheduleAutosave(id)])
}

///|
pub fn Workspace::autosave_elapsed(
  self : Self,
  id : DocumentId,
  seq? : Int32,
) -> (Workspace, Array[Effect]) {
  guard self.docs.get(id) is Some(doc) && !doc.deleting && doc.save is Dirty else {
    return (self, [])
  }
  if seq is Some(expected) && doc.edit_seq != expected {
    return (self, [])
  }
  self.persist_doc(doc)
}

///|
pub fn Workspace::flush_all(self : Self) -> (Workspace, Array[Effect]) {
  let mut state = self
  let effects : Array[Effect] = []
  for _, doc in self.docs {
    if !doc.deleting && (doc.save is Dirty || doc.save is SaveFailed) {
      let (next, eff) = state.persist_doc(doc)
      state = next
      effects.append(eff)
    }
  }
  (state, effects)
}

///|
pub fn Workspace::retry_save(
  self : Self,
  id : DocumentId,
) -> (Workspace, Array[Effect]) {
  guard self.docs.get(id) is Some(doc) &&
    !doc.deleting &&
    doc.save is SaveFailed else {
    return (self, [])
  }
  self.persist_doc(doc)
}

///|
pub fn Workspace::save_completed(
  self : Self,
  req_id : Int32,
  id : DocumentId,
  ok : Bool,
) -> (Workspace, Array[Effect]) {
  guard self.docs.get(id) is Some(doc) else { return (self, []) }
  if self.opening_commit is Some((cid, creq)) && cid == id && creq == req_id {
    if ok {
      let saved_doc = { ..doc, save: Saved, saved_text: Some(doc.text), }
      let next = {
        ..self.with_doc(saved_doc),
        opening_remote: None,
        opening_commit: None,
        open_failed: None,
      }
      return next.maybe_deliver(saved_doc)
    } else {
      return (
        {
          ..self.without_doc(id),
          opening_remote: None,
          opening_commit: None,
          open_failed: Some(id),
        },
        [],
      )
    }
  }
  match doc.save {
    Saving(active) if active == req_id =>
      if ok {
        let saved_doc = { ..doc, save: Saved, saved_text: Some(doc.text), }
        if saved_doc.deleting && sync_base_revision(saved_doc.sync) is None {
          let del_req = self.next_req_id
          let next = { ..self.with_doc(saved_doc), next_req_id: del_req + 1, }
          (next, [DeleteDoc(del_req, id)])
        } else {
          self.with_doc(saved_doc).maybe_deliver(saved_doc)
        }
      } else if doc.deleting {
        let restored_save : SaveState = if doc.saved_text == Some(doc.text) {
          Saved
        } else {
          SaveFailed
        }
        (self.with_doc({ ..doc, deleting: false, save: restored_save, }), [])
      } else {
        (self.with_doc({ ..doc, save: SaveFailed, }), [])
      }
    Dirty if ok => self.persist_doc(doc)
    _ => (self, [])
  }
}

///|
pub fn Workspace::delete(
  self : Self,
  id : DocumentId,
) -> (Workspace, Array[Effect]) {
  guard self.docs.get(id) is Some(doc) && !doc.deleting else {
    return (self, [])
  }
  if doc.ephemeral {
    return (self.without_doc(id), [])
  }
  let deleting_doc = { ..doc, deleting: true, }
  match doc.account {
    Some(_) => self.persist_doc(deleting_doc)
    None => {
      let req_id = self.next_req_id
      let next = { ..self.with_doc(deleting_doc), next_req_id: req_id + 1, }
      (next, [DeleteDoc(req_id, id)])
    }
  }
}

///|
pub fn Workspace::delete_completed(
  self : Self,
  _req_id : Int32,
  id : DocumentId,
  ok : Bool,
) -> Workspace {
  guard self.docs.get(id) is Some(doc) && doc.deleting else { return self }
  if ok {
    self.without_doc(id)
  } else {
    let restored_save : SaveState = if doc.saved_text == Some(doc.text) {
      Saved
    } else {
      doc.save
    }
    self.with_doc({ ..doc, deleting: false, save: restored_save, })
  }
}

///|
pub fn Workspace::link_to_account(
  self : Self,
  id : DocumentId,
) -> (Workspace, Array[Effect]) {
  guard self.current_account() is Some(acc) &&
    self.docs.get(id) is Some(doc) &&
    doc.account is None &&
    !doc.deleting else {
    return (self, [])
  }
  let linked = { ..doc, account: Some(acc), sync: Local, }
  self.persist_doc(linked)
}

///|
pub fn Workspace::retry_account(self : Self) -> (Workspace, Array[Effect]) {
  match self.session {
    SessionUnavailable | SignedOut =>
      ({ ..self, session: Checking, }, [ResolveAccount])
    SignedIn(acc, _) if self.catalog_status is Unavailable =>
      ({ ..self, catalog_status: Loading, }, [Discover(acc)])
    _ => (self, [])
  }
}

///|
pub fn Workspace::recheck_account(self : Self) -> (Workspace, Array[Effect]) {
  match self.session {
    SignedIn(_, _) => {
      let cleaned = match self.opening_commit {
        Some((cid, _)) => self.without_doc(cid)
        None => self
      }
      (
        {
          ..cleaned,
          rechecking: true,
          opening_remote: None,
          opening_commit: None,
          open_seq: cleaned.open_seq + 1,
        },
        [ResolveAccount],
      )
    }
    SessionUnavailable | SignedOut =>
      (
        {
          ..self,
          session: Checking,
          rechecking: false,
          opening_remote: None,
          open_failed: None,
          open_seq: self.open_seq + 1,
        },
        [ResolveAccount],
      )
    Checking | SigningOut(_, _) | SignOutFailed(_, _) => (self, [])
  }
}

///|
pub fn Workspace::account_resolved(
  self : Self,
  result : AccountResult,
) -> (Workspace, Array[Effect]) {
  match result {
    SignedOut =>
      (
        {
          ..self,
          session: SignedOut,
          rechecking: false,
          remote_catalog: Map([]),
          catalog_status: Idle,
          opening_remote: None,
          open_failed: None,
        },
        [],
      )
    AccountUnavailable =>
      (
        {
          ..self,
          session: SessionUnavailable,
          rechecking: false,
          catalog_status: Idle,
        },
        [],
      )
    Resolved(acc, name) => {
      let same_account = self.current_account() == Some(acc)
      let mut state = {
        ..self,
        session: SignedIn(acc, name),
        rechecking: false,
        remote_catalog: if same_account {
          self.remote_catalog
        } else {
          Map([])
        },
        catalog_status: if same_account && self.catalog_status is Ready {
          Ready
        } else {
          Loading
        },
        opening_remote: if same_account {
          self.opening_remote
        } else {
          None
        },
        open_failed: if same_account {
          self.open_failed
        } else {
          None
        },
      }
      let effects : Array[Effect] = [Discover(acc)]
      for _, doc in state.docs {
        if doc.account == Some(acc) {
          let (next, eff) = state.maybe_deliver(doc)
          state = next
          effects.append(eff)
        }
      }
      (state, effects)
    }
  }
}

///|
pub fn Workspace::begin_logout(self : Self) -> (Workspace, Array[Effect]) {
  match self.session {
    SignedIn(acc, name) | SignOutFailed(acc, name) =>
      ({ ..self, session: SigningOut(acc, name), }, [SignOut])
    _ => (self, [])
  }
}

///|
pub fn Workspace::logout_completed(self : Self, ok : Bool) -> Workspace {
  match self.session {
    SigningOut(acc, name) =>
      if ok {
        {
          ..self,
          session: SignedOut,
          remote_catalog: Map([]),
          catalog_status: Idle,
          opening_remote: None,
          open_failed: None,
        }
      } else {
        { ..self, session: SignOutFailed(acc, name), }
      }
    _ => self
  }
}

///|
pub fn Workspace::discovery_completed(
  self : Self,
  account : AccountId,
  result : DiscoveryResult,
) -> (Workspace, Array[Effect]) {
  guard self.current_account() == Some(account) else { return (self, []) }
  match result {
    AccountChanged => ({ ..self, session: Checking, }, [ResolveAccount])
    Unavailable => ({ ..self, catalog_status: Unavailable, }, [])
    Discovered(entries) => {
      let catalog : Map[DocumentId, RemoteEntry] = Map([])
      let effects : Array[Effect] = []
      for entry in entries {
        catalog[entry.document_id()] = entry
      }
      let mut state = {
        ..self,
        remote_catalog: catalog,
        catalog_status: Ready,
      }
      if state.opening_commit is Some((cid, _)) &&
        catalog.get(cid) is Some(entry) &&
        state.docs.get(cid) is Some(doc) {
        let local_rev = sync_base_revision(doc.sync).map_or(0.0, r => r.value())
        if entry.revision().value() > local_rev {
          state = {
            ..state.without_doc(cid),
            opening_remote: Some(cid),
            opening_commit: None,
            open_failed: None,
            open_seq: state.open_seq + 1,
          }
          effects.push(FetchRemote(account, cid))
        }
      }
      // Check if any locally synced doc has a newer remote revision.
      for id, doc in state.docs {
        if doc.account != Some(account) ||
          doc.deleting ||
          (state.opening_commit is Some((cid, _)) && cid == id) {
          continue
        }
        if catalog.get(id) is Some(entry) {
          let local_rev = sync_base_revision(doc.sync).map_or(0.0, r => {
            r.value()
          })
          if entry.revision().value() > local_rev &&
            !(doc.sync is Pending(_, _, _)) {
            effects.push(FetchRemote(account, id))
          }
        }
      }
      (state, effects)
    }
  }
}

///|
pub fn Workspace::open_remote(
  self : Self,
  id : DocumentId,
) -> (Workspace, Array[Effect]) {
  guard self.current_account() is Some(acc) else { return (self, []) }
  if self.docs.contains(id) {
    return ({ ..self, opening_remote: None, open_failed: None, }, [])
  }
  (
    {
      ..self,
      opening_remote: Some(id),
      open_failed: None,
      open_seq: self.open_seq + 1,
    },
    [FetchRemote(acc, id)],
  )
}

///|
pub fn Workspace::cancel_open(self : Self) -> Workspace {
  let cleaned = match self.opening_commit {
    Some((cid, _)) => self.without_doc(cid)
    None => self
  }
  {
    ..cleaned,
    opening_remote: None,
    opening_commit: None,
    open_failed: None,
    open_seq: cleaned.open_seq + 1,
  }
}

///|
pub fn Workspace::remote_fetched(
  self : Self,
  account : AccountId,
  id : DocumentId,
  result : RemoteResult,
) -> (Workspace, Array[Effect]) {
  guard self.current_account() == Some(account) else { return (self, []) }
  match result {
    AccountChanged => ({ ..self, session: Checking, }, [ResolveAccount])
    Unavailable =>
      if self.opening_remote == Some(id) {
        ({ ..self, opening_remote: None, open_failed: Some(id), }, [])
      } else {
        (self, [])
      }
    Found(remote) => {
      let was_opening = self.opening_remote == Some(id)
      let state = if was_opening {
        { ..self, opening_remote: None, open_failed: None, }
      } else {
        self
      }
      match state.docs.get(id) {
        None =>
          match remote {
            Present(rev, text, changed_at) => {
              guard was_opening else { return (state, []) }
              let doc : Doc = {
                id,
                text,
                saved_text: None,
                changed_at,
                account: Some(account),
                sync: Synced(rev, text),
                save: Dirty,
                deleting: false,
                ephemeral: false,
                edit_seq: 0,
              }
              let req_id = state.next_req_id
              let (persisted, eff) = state.persist_doc(doc)
              (
                {
                  ..persisted,
                  opening_remote: Some(id),
                  opening_commit: Some((id, req_id)),
                  open_failed: None,
                },
                eff,
              )
            }
            Deleted(_) | Missing => {
              let catalog = state.remote_catalog.copy()
              catalog.remove(id)
              ({ ..state, remote_catalog: catalog, }, [])
            }
          }
        Some(doc) => {
          let base_rev = sync_base_revision(doc.sync)
          let synced_text = synced_text_of(doc.sync)
          let local_clean = synced_text.map_or(false, t => t == doc.text)
          let next_sync : SyncState = match remote {
            Present(rev, rtext, _) if rtext == doc.text => Synced(rev, rtext)
            Present(_, _, _) | Deleted(_) if local_clean =>
              UpdateAvailable(base_rev, remote)
            Present(_, _, _) | Deleted(_) => Diverged(base_rev, remote)
            Missing => Local
          }
          let next_doc = { ..doc, sync: next_sync, }
          state.persist_doc(next_doc)
        }
      }
    }
  }
}

///|
pub fn Workspace::delivery_completed(
  self : Self,
  account : AccountId,
  id : DocumentId,
  op_id : OperationId,
  result : DeliveryResult,
) -> (Workspace, Array[Effect]) {
  guard self.docs.get(id) is Some(doc) &&
    doc.account == Some(account) &&
    doc.sync is Pending(base_rev, prev_text, op) &&
    op.id == op_id else {
    return (self, [])
  }
  match result {
    Acknowledged(rev) =>
      match op.content {
        Delete => {
          let req_id = self.next_req_id
          let next = { ..self, next_req_id: req_id + 1, }
          (next, [DeleteDoc(req_id, id)])
        }
        Save(sent_text, _) => {
          let next_doc = { ..doc, sync: Synced(rev, sent_text), }
          let (persisted, eff1) = self.persist_doc(next_doc)
          // If the user edited again while in flight, push the next revision after save.
          let _ = persisted
          (persisted, eff1)
        }
      }
    RevisionConflict => {
      let next_doc = { ..doc, sync: Failed(base_rev, prev_text, true, None), }
      (self.with_doc(next_doc), [FetchRemote(account, id)])
    }
    AccountChanged => {
      let next_doc = { ..doc, sync: Failed(base_rev, prev_text, true, None), }
      ({ ..self.with_doc(next_doc), session: Checking, }, [ResolveAccount])
    }
    OperationRejected => {
      let next_doc = { ..doc, sync: Failed(base_rev, prev_text, true, None), }
      (self.with_doc(next_doc), [])
    }
    DocumentTooLarge => {
      let next_doc = { ..doc, sync: Failed(base_rev, prev_text, false, None), }
      self.persist_doc(next_doc)
    }
    Unavailable => {
      let next_doc = {
        ..doc,
        sync: Failed(base_rev, prev_text, true, Some(op)),
      }
      (self.with_doc(next_doc), [])
    }
  }
}

///|
pub fn Workspace::accept_remote(
  self : Self,
  id : DocumentId,
) -> (Workspace, Array[Effect]) {
  guard self.docs.get(id) is Some(doc) &&
    doc.sync is (UpdateAvailable(_, remote) | Diverged(_, remote)) else {
    return (self, [])
  }
  match remote {
    Present(rev, text, changed_at) => {
      let next_doc = {
        ..doc,
        text,
        changed_at,
        sync: Synced(rev, text),
        deleting: false,
      }
      self.persist_doc(next_doc)
    }
    Deleted(_) | Missing => {
      let req_id = self.next_req_id
      let deleting_doc = { ..doc, deleting: true, }
      let next = { ..self.with_doc(deleting_doc), next_req_id: req_id + 1, }
      (next, [DeleteDoc(req_id, id)])
    }
  }
}

///|
pub fn Workspace::retry_sync(
  self : Self,
  id : DocumentId,
) -> (Workspace, Array[Effect]) {
  guard self.docs.get(id) is Some(doc) &&
    doc.sync is Failed(base_rev, prev_text, true, retry_op) else {
    return (self, [])
  }
  if retry_op is Some(op) &&
    doc.account is Some(acc) &&
    self.current_account() == Some(acc) &&
    !doc.ephemeral &&
    doc.save is Saved {
    let matches_doc = match op.content {
      Delete => doc.deleting
      Save(text, _) => !doc.deleting && text == doc.text
    }
    if matches_doc {
      let next_doc = { ..doc, sync: Pending(base_rev, prev_text, op), }
      return (self.with_doc(next_doc), [Deliver(acc, doc.id, op)])
    }
  }
  let reset_sync : SyncState = match (base_rev, prev_text) {
    (Some(rev), Some(t)) => Synced(rev, t)
    _ => Local
  }
  let next_doc = { ..doc, sync: reset_sync, }
  self.with_doc(next_doc).maybe_deliver(next_doc)
}

///|
pub fn Workspace::discard_ephemeral(self : Self, id : DocumentId) -> Workspace {
  match self.docs.get(id) {
    Some(doc) if doc.ephemeral && doc.text == "" => self.without_doc(id)
    _ => self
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
