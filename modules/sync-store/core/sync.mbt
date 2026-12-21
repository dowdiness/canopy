///|
/// Start or resume a sync delivery for `doc` if it is linked to the active
/// account, locally saved, and has a durable or pending change to send.
fn Workspace::maybe_deliver(
  self : Self,
  doc : Doc,
  ids~ : IdGen,
) -> (Workspace, Array[Effect]) {
  guard doc.replica is Some(rep) && self.current_account() == Some(rep.account) else {
    return (self, [])
  }
  guard doc.lifecycle is (Live | Tombstone) && doc.save is Saved else {
    return (self, [])
  }
  // Reuse an already-durable PendingOp (from RetryWait after network failure or reload)
  // without touching IndexedDB or rotating its OperationId.
  if rep.phase is RetryWait(Some(op)) {
    let matches_doc = match op.content {
      Delete => doc.lifecycle is Tombstone
      Save(text, _) => doc.lifecycle is Live && text == doc.text
    }
    if matches_doc {
      let next_doc = { ..doc, replica: Some({ ..rep, phase: Sending(op), }), }
      return (self.with_doc(next_doc), [Deliver(rep.account, doc.id, op)])
    }
  }
  // Otherwise, if a new operation is needed, persist it to IndexedDB first (WAL).
  // Delivery starts in `save_completed` once the WAL write succeeds.
  let needs_stage = match (doc.lifecycle, rep.phase) {
    (Tombstone, Ready | RetryWait(_)) => rep.baseline is Present(_, _, _)
    (Live, Ready | RetryWait(_)) => rep.baseline.text() != Some(doc.text)
    _ => false
  }
  if !needs_stage {
    return (self, [])
  }
  let reset = { ..doc, replica: Some({ ..rep, phase: Ready, }), }
  self.with_doc(reset).persist_doc(reset, ids~)
}

///|
pub fn Workspace::link_to_account(
  self : Self,
  id : DocumentId,
  ids~ : IdGen,
) -> (Workspace, Array[Effect]) {
  guard self.current_account() is Some(acc) &&
    self.docs.get(id) is Some(doc) &&
    doc.replica is None &&
    doc.lifecycle is (Draft | Live) else {
    return (self, [])
  }
  let linked = {
    ..doc,
    lifecycle: Live,
    replica: Some({ account: acc, baseline: Missing, phase: Ready, }),
  }
  self.persist_doc(linked, ids~)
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
  ids~ : IdGen,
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
      for _, doc in state.docs {
        if doc.account() == Some(acc) {
          let (next, eff) = state.maybe_deliver(doc, ids~)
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
        let local_rev = doc.baseline().revision().map_or(0.0, r => r.value())
        if entry.revision().value() > local_rev {
          state = { ..state.clear_remote_open(), remote_open: Fetching(cid), }
          effects.push(FetchRemote(account, cid))
        }
      }
      // Check if any locally synced doc has a newer remote revision.
      for id, doc in state.docs {
        guard doc.replica is Some(rep) &&
          rep.account == account &&
          doc.lifecycle is Live &&
          !state.is_committing(id) else {
          continue
        }
        if catalog.get(id) is Some(entry) {
          let local_rev = rep.baseline.revision().map_or(0.0, r => r.value())
          if entry.revision().value() > local_rev &&
            !(rep.phase is (Staging(_) | Sending(_))) {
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
  ids~ : IdGen,
) -> (Workspace, Array[Effect]) {
  guard self.docs.get(id) is Some(doc) &&
    doc.replica is Some(rep) &&
    rep.account == account &&
    rep.phase is Sending(op) &&
    op.id == op_id else {
    return (self, [])
  }
  match result {
    Acknowledged(rev) =>
      match op.content {
        Delete => {
          let req_id = self.next_req_id
          let next = {
            ..self.without_remote_entry(id),
            next_req_id: req_id + 1,
          }
          (next, [DeleteDoc(req_id, id)])
        }
        Save(sent_text, sent_time) => {
          let next_rep : Replica = {
            ..rep,
            baseline: Present(rev, sent_text, sent_time),
            phase: Ready,
          }
          let next_doc = { ..doc, replica: Some(next_rep), }
          self.persist_doc(next_doc, ids~)
        }
      }
    RevisionConflict => {
      let next_doc = {
        ..doc,
        replica: Some({ ..rep, phase: RetryWait(None), }),
      }
      (self.with_doc(next_doc), [FetchRemote(account, id)])
    }
    AccountChanged => {
      let next_doc = {
        ..doc,
        replica: Some({ ..rep, phase: RetryWait(None), }),
      }
      let (saved_ws, save_eff) = self.persist_raw(next_doc)
      let effs : Array[Effect] = []
      effs.append(save_eff)
      effs.push(ResolveAccount)
      ({ ..saved_ws, session: Checking, }, effs)
    }
    OperationRejected => {
      let reset_doc = { ..doc, replica: Some({ ..rep, phase: Ready, }), }
      self.with_doc(reset_doc).persist_doc(reset_doc, ids~)
    }
    DocumentTooLarge => {
      let next_doc = {
        ..doc,
        replica: Some({ ..rep, phase: PausedTooLarge, }),
      }
      self.persist_raw(next_doc)
    }
    Unavailable => {
      // The durable PendingOp is already persisted in IndexedDB (WAL);
      // preserve it in RetryWait so retries and restarts reuse the exact OperationId.
      let next_doc = {
        ..doc,
        replica: Some({ ..rep, phase: RetryWait(Some(op)), }),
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
    doc.replica is Some(rep) &&
    rep.phase is (UpdateAvailable(remote) | Diverged(remote)) else {
    return (self, [])
  }
  match remote {
    Present(rev, text, changed_at) => {
      let next_doc = {
        ..doc,
        text,
        changed_at,
        lifecycle: Live,
        replica: Some({
          ..rep,
          baseline: Present(rev, text, changed_at),
          phase: Ready,
        }),
      }
      self.persist_raw(next_doc)
    }
    Deleted(_) | Missing => {
      let req_id = self.next_req_id
      let deleting_doc = { ..doc, lifecycle: DeletingLocal, }
      let next = {
        ..self.with_doc(deleting_doc).without_remote_entry(id),
        next_req_id: req_id + 1,
      }
      (next, [DeleteDoc(req_id, id)])
    }
  }
}

///|
pub fn Workspace::retry_sync(
  self : Self,
  id : DocumentId,
  ids~ : IdGen,
) -> (Workspace, Array[Effect]) {
  guard self.docs.get(id) is Some(doc) &&
    doc.replica is Some({ phase: RetryWait(_), .. }) else {
    return (self, [])
  }
  self.maybe_deliver(doc, ids~)
}
