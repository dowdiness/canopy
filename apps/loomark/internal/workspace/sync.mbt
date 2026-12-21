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
            let req_id = self.next_req_id
            let next = { ..doc, sync: Pending(Some(rev), None, op), }
            let ws = { ..self.with_doc(next), next_req_id: req_id + 1, }
            return (ws, [SaveDoc(req_id, next), Deliver(acc, doc.id, op)])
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
  let req_id = self.next_req_id
  let next = { ..doc, sync: Pending(base_rev, synced_text_of(doc.sync), op), }
  let ws = { ..self.with_doc(next), next_req_id: req_id + 1, }
  (ws, [SaveDoc(req_id, next), Deliver(acc, doc.id, op)])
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
      let cleaned = match self.remote_open {
        Fetching(_) | Committing(_, _) => self.clear_remote_open()
        Idle | Failed(_) => { ..self, open_seq: self.open_seq + 1, }
      }
      ({ ..cleaned, rechecking: true, }, [ResolveAccount])
    }
    SessionUnavailable | SignedOut =>
      (
        { ..self.clear_remote_open(), session: Checking, rechecking: false, },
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
          ..self.clear_remote_open(),
          session: SignedOut,
          rechecking: false,
          remote_catalog: Map([]),
          catalog_status: Idle,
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
      let base = if same_account { self } else { self.clear_remote_open() }
      let mut state = {
        ..base,
        session: SignedIn(acc, name),
        rechecking: false,
        remote_catalog: if same_account {
          base.remote_catalog
        } else {
          Map([])
        },
        catalog_status: if same_account && base.catalog_status is Ready {
          Ready
        } else {
          Loading
        },
      }
      let effects : Array[Effect] = [Discover(acc)]
      for id, doc in state.docs {
        if doc.account == Some(acc) {
          let (next, eff) = if doc.sync is Failed(_, _, true, _) {
            state.retry_sync(id)
          } else {
            state.maybe_deliver(doc)
          }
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
          ..self.clear_remote_open(),
          session: SignedOut,
          remote_catalog: Map([]),
          catalog_status: Idle,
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
      if state.remote_open is Committing(cid, _) &&
        catalog.get(cid) is Some(entry) &&
        state.docs.get(cid) is Some(doc) {
        let local_rev = sync_base_revision(doc.sync).map_or(0.0, r => r.value())
        if entry.revision().value() > local_rev {
          state = { ..state.clear_remote_open(), remote_open: Fetching(cid), }
          effects.push(FetchRemote(account, cid))
        }
      }
      // Check if any locally synced doc has a newer remote revision.
      for id, doc in state.docs {
        if doc.account != Some(account) ||
          doc.deleting ||
          state.is_committing(id) {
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
          self.persist_doc(next_doc)
        }
      }
    RevisionConflict => {
      let next_doc = { ..doc, sync: Failed(base_rev, prev_text, true, None), }
      (self.with_doc(next_doc), [FetchRemote(account, id)])
    }
    AccountChanged => {
      let req_id = self.next_req_id
      let next_doc = { ..doc, sync: Failed(base_rev, prev_text, true, None), }
      (
        {
          ..self.with_doc(next_doc),
          session: Checking,
          next_req_id: req_id + 1,
        },
        [SaveDoc(req_id, next_doc), ResolveAccount],
      )
    }
    OperationRejected => {
      let reset_sync : SyncState = match (base_rev, prev_text) {
        (Some(rev), Some(t)) => Synced(rev, t)
        _ => Local
      }
      let reset_doc = { ..doc, sync: reset_sync, }
      self.with_doc(reset_doc).maybe_deliver(reset_doc)
    }
    DocumentTooLarge => {
      let next_doc = { ..doc, sync: Failed(base_rev, prev_text, false, None), }
      self.persist_doc(next_doc)
    }
    Unavailable => {
      let req_id = self.next_req_id
      let next_doc = {
        ..doc,
        sync: Failed(base_rev, prev_text, true, Some(op)),
      }
      (
        { ..self.with_doc(next_doc), next_req_id: req_id + 1, },
        [SaveDoc(req_id, next_doc)],
      )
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
