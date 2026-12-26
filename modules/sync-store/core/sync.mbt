///|
/// Start or resume a sync delivery for `doc` if it is linked to the active
/// account, locally saved, and has a durable or pending change to send.
fn Workspace::maybe_deliver(self : Self, doc : Doc, ids~ : IdGen) -> Transition {
  guard doc.replica is Some(rep) && self.current_account() == Some(rep.account) else {
    return Transition::pure(self)
  }
  guard doc.lifecycle is (Live | Tombstone) && doc.save is Saved else {
    return Transition::pure(self)
  }
  // A change whose answer is missing goes first, unaltered, even when the text
  // has changed or been deleted since: only the server knows whether it arrived.
  if rep.phase is RetryWait(Some(op)) {
    let next_doc = { ..doc, replica: Some({ ..rep, phase: Sending(op), }), }
    return Transition::of(self.with_doc(next_doc), io=[
      Deliver(rep.account, doc.id, op),
    ])
  }
  if doc.lifecycle is Tombstone && rep.baseline is Missing {
    return if rep.phase.unanswered() is None {
      self.forget(doc.id, rep.account)
    } else {
      Transition::pure(self)
    }
  }
  // Otherwise, if a new operation is needed, persist it to storage first (WAL).
  // Delivery starts in `save_completed` once the WAL write succeeds.
  let needs_stage = match (doc.lifecycle, rep.phase) {
    (Tombstone, Ready | RetryWait(_)) =>
      rep.baseline is Present(_, _, _) &&
      rep.baseline.next_base_revision() is Some(_)
    (Live, Ready | RetryWait(_)) =>
      rep.baseline.text() != Some(doc.text) &&
      rep.baseline.next_base_revision() is Some(_)
    _ => false
  }
  if !needs_stage {
    return Transition::pure(self)
  }
  let reset = { ..doc, replica: Some({ ..rep, phase: Ready, }), }
  self.with_doc(reset).persist_doc(reset, ids~)
}

///|
/// Remove a document from this device that the cloud does not have any more.
fn Workspace::forget(
  self : Self,
  id : DocumentId,
  account : AccountId,
) -> Transition {
  let req_id = self.next_req_id
  let next = { ..self.without_remote_entry(id), next_req_id: req_id + 1, }
  Transition::of(next, io=[DeleteDoc(req_id, id, Some(account))])
}

///|
pub fn Workspace::link_to_account(
  self : Self,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  guard self.current_account() is Some(acc) &&
    self.docs.get(id) is Some(doc) &&
    doc.replica is None &&
    doc.lifecycle is Live else {
    return Transition::pure(self)
  }
  let linked = {
    ..doc,
    replica: Some({ account: acc, baseline: Missing, phase: Ready, }),
  }
  self.persist_doc(linked, ids~)
}

///|
pub fn Workspace::retry_account(self : Self) -> Transition {
  match self.session {
    SessionUnavailable | SignedOut =>
      Transition::of({ ..self, session: Checking, }, io=[ResolveAccount])
    SignedIn(acc, _) if self.catalog_status is Unavailable =>
      Transition::of({ ..self, catalog_status: Loading, }, io=[Discover(acc)])
    _ => Transition::pure(self)
  }
}

///|
pub fn Workspace::recheck_account(self : Self) -> Transition {
  match self.session {
    SignedIn(_, _) => {
      let cleaned = match self.remote_open {
        Fetching(_) | Committing(_, _) => self.clear_remote_open()
        Idle | Failed(_) => { ..self, open_seq: self.open_seq + 1, }
      }
      Transition::of({ ..cleaned, rechecking: true, }, io=[ResolveAccount])
    }
    SessionUnavailable | SignedOut =>
      Transition::of(
        { ..self.clear_remote_open(), session: Checking, rechecking: false, },
        io=[ResolveAccount],
      )
    Checking | SigningOut(_, _) | SignOutFailed(_, _) => Transition::pure(self)
  }
}

///|
fn Workspace::account_resolved(
  self : Self,
  result : AccountResult,
  ids~ : IdGen,
) -> Transition {
  match result {
    SignedOut =>
      Transition::pure({
        ..self.clear_remote_open(),
        session: SignedOut,
        rechecking: false,
        remote_catalog: Map([]),
        catalog_status: Idle,
      })
    AccountUnavailable =>
      Transition::pure({
        ..self,
        session: SessionUnavailable,
        rechecking: false,
        catalog_status: Idle,
      })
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
      let io : Array[IoEffect] = [Discover(acc)]
      let events : Array[Event] = []
      for _, doc in state.docs {
        if doc.account() == Some(acc) {
          let tr = state.maybe_deliver(doc, ids~)
          state = tr.workspace
          io.append(tr.io)
          events.append(tr.events)
        }
      }
      { workspace: state, io, events, }
    }
  }
}

///|
pub fn Workspace::begin_logout(self : Self) -> Transition {
  match self.session {
    SignedIn(acc, name) | SignOutFailed(acc, name) =>
      Transition::of({ ..self, session: SigningOut(acc, name), }, io=[SignOut])
    _ => Transition::pure(self)
  }
}

///|
fn Workspace::logout_completed(self : Self, ok : Bool) -> Workspace {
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
fn Workspace::discovery_completed(
  self : Self,
  account : AccountId,
  result : DiscoveryResult,
) -> Transition {
  guard self.current_account() == Some(account) else {
    return Transition::pure(self)
  }
  match result {
    AccountChanged =>
      Transition::of({ ..self, session: Checking, }, io=[ResolveAccount])
    Unavailable => Transition::pure({ ..self, catalog_status: Unavailable, })
    Discovered(entries) => {
      let catalog : Map[DocumentId, RemoteEntry] = Map([])
      let io : Array[IoEffect] = []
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
          io.push(FetchRemote(account, cid, Some(state.open_seq)))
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
            rep.phase.unanswered() is None {
            let open_gen = if state.is_opening(id) {
              Some(state.open_seq)
            } else {
              None
            }
            io.push(FetchRemote(account, id, open_gen))
          }
        }
      }
      Transition::of(state, io~)
    }
  }
}

///|
/// Store and send what the document is now, in place of a refused change.
fn Workspace::replace_refused(
  self : Self,
  doc : Doc,
  rep : Replica,
  ids~ : IdGen,
) -> Transition {
  let next_doc = { ..doc, replica: Some({ ..rep, phase: Ready, }), }
  self.with_doc(next_doc).persist_doc(next_doc, ids~)
}

///|
fn Workspace::delivery_completed(
  self : Self,
  account : AccountId,
  id : DocumentId,
  op_id : OperationId,
  result : DeliveryResult,
  ids~ : IdGen,
) -> Transition {
  guard self.docs.get(id) is Some(doc) &&
    doc.replica is Some(rep) &&
    rep.account == account &&
    rep.phase is Sending(op) &&
    op.id == op_id else {
    return Transition::pure(self)
  }
  // A second local write could fail after the first had stored the deletion. So
  // this only takes note; storing the deletion ends with what is left to send.
  if doc.lifecycle is DeletingLocal {
    let next_rep : Replica = match (result, op.content) {
      (Acknowledged(rev), Save(text, time) | Create(text, time, _)) =>
        { ..rep, baseline: Present(rev, text, time), phase: Ready, }
      (Unavailable, _) => { ..rep, phase: RetryWait(Some(op)), }
      _ => { ..rep, phase: RetryWait(None), }
    }
    let next = self.with_doc({ ..doc, replica: Some(next_rep), })
    return if result is AccountChanged {
      Transition::of({ ..next, session: Checking, }, io=[ResolveAccount])
    } else {
      Transition::pure(next)
    }
  }
  match result {
    Acknowledged(rev) =>
      match op.content {
        Delete => self.forget(id, account)
        // Nothing here sends a path alone.
        Move(_) => Transition::pure(self)
        Save(sent_text, sent_time) | Create(sent_text, sent_time, _) => {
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
      let open_gen = if self.is_opening(id) {
        Some(self.open_seq)
      } else {
        None
      }
      Transition::of(self.with_doc(next_doc), io=[
        FetchRemote(account, id, open_gen),
      ])
    }
    AccountChanged => {
      let next_doc = {
        ..doc,
        replica: Some({ ..rep, phase: RetryWait(None), }),
      }
      let tr = self.persist_raw(next_doc)
      let io = tr.io.copy()
      io.push(ResolveAccount)
      {
        workspace: { ..tr.workspace, session: Checking, },
        io,
        events: tr.events,
      }
    }
    OperationRejected => self.replace_refused(doc, rep, ids~)
    // Only the text that was sent is known to be too large, and a deletion does
    // not depend on it.
    DocumentTooLarge if op.content is (Save(sent, _) | Create(sent, _, _)) &&
      (sent != doc.text || doc.is_deleting()) =>
      self.replace_refused(doc, rep, ids~)
    DocumentTooLarge => {
      let next_doc = {
        ..doc,
        replica: Some({ ..rep, phase: Paused(DocumentTooLarge), }),
      }
      self.persist_raw(next_doc)
    }
    Unavailable => {
      // The durable PendingOp is already persisted in storage (WAL);
      // preserve it in RetryWait so retries and restarts reuse the exact OperationId.
      let next_doc = {
        ..doc,
        replica: Some({ ..rep, phase: RetryWait(Some(op)), }),
      }
      Transition::pure(self.with_doc(next_doc))
    }
  }
}

///|
pub fn Workspace::accept_remote(self : Self, id : DocumentId) -> Transition {
  guard self.docs.get(id) is Some(doc) &&
    doc.replica is Some(rep) &&
    rep.phase is (UpdateAvailable(remote) | Diverged(remote)) else {
    return Transition::pure(self)
  }
  match remote {
    Present(rev, text, changed_at, ..) => {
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
      let deleting_doc = { ..doc, lifecycle: DeletingLocal, }
      self.with_doc(deleting_doc).forget(id, rep.account)
    }
  }
}

///|
pub fn Workspace::retry_sync(
  self : Self,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  guard self.docs.get(id) is Some(doc) &&
    doc.replica is Some({ phase: RetryWait(_), .. }) else {
    return Transition::pure(self)
  }
  self.maybe_deliver(doc, ids~)
}
