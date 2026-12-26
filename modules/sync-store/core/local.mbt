///|
/// Prepare a replica's WAL operation if this document is eligible to start
/// a new delivery as part of the upcoming IndexedDB write.
fn Workspace::stage_replica(self : Self, doc : Doc, ids~ : IdGen) -> Replica? {
  match doc.replica {
    None => None
    Some(rep) => {
      guard self.current_account() == Some(rep.account) else {
        return Some(rep)
      }
      match doc.lifecycle {
        DeletingLocal | Tombstone =>
          match (rep.baseline, rep.phase) {
            (Present(_, _, _), Ready | RetryWait(None)) =>
              match rep.baseline.next_base_revision() {
                Some(base_revision) => {
                  let op : PendingOp = {
                    id: (ids.operation_id)(),
                    base_revision,
                    content: Delete,
                  }
                  Some({ ..rep, phase: Staging(op), })
                }
                None => Some(rep)
              }
            _ => Some(rep)
          }
        Live =>
          match rep.phase {
            Ready if rep.baseline.text() != Some(doc.text) =>
              match rep.baseline.next_base_revision() {
                Some(base_revision) => {
                  let op : PendingOp = {
                    id: (ids.operation_id)(),
                    base_revision,
                    content: Save(doc.text, doc.changed_at),
                  }
                  Some({ ..rep, phase: Staging(op), })
                }
                None => Some({ ..rep, phase: Paused(RevisionLimitReached), })
              }
            _ => Some(rep)
          }
      }
    }
  }
}

///|
/// Cancel an uncommitted Staging operation back to Ready.
fn cancel_staging(replica : Replica?) -> Replica? {
  match replica {
    Some({ phase: Staging(_), .. } as rep) => Some({ ..rep, phase: Ready, })
    other => other
  }
}

///|
/// Persist an uncommitted conflict-fork pair atomically as a single CommitFork
/// I/O effect so the server version can never overwrite the original local copy
/// without durably saving the recovery document in the same transaction.
fn Workspace::commit_fork_pair(
  self : Self,
  original_id : DocumentId,
  recovery_id : DocumentId,
  ids? : IdGen,
) -> Transition {
  guard self.docs.get(recovery_id) is Some(recovery_doc) &&
    self.docs.get(original_id) is Some(original_doc) else {
    return Transition::pure(self)
  }
  let req_id = self.next_req_id
  let next_recovery : Doc = { ..recovery_doc, save: Saving(req_id), }
  let orig_replica = match ids {
    Some(id_gen) => self.stage_replica(original_doc, ids=id_gen)
    None => original_doc.replica
  }
  let next_original : Doc = {
    ..original_doc,
    replica: orig_replica,
    save: Saving(req_id),
  }
  let next = {
    ..self
    .with_doc(next_recovery)
    .with_doc(next_original)
    .with_pending_fork({ original_id, recovery_id, in_flight: Some(req_id), }),
    next_req_id: req_id + 1,
  }
  Transition::of(next, io=[CommitFork(req_id, next_recovery, next_original)])
}

///|
/// Persist a document to local storage immediately, staging any ready sync
/// operation into the same write (Write-Ahead Log).
/// If the document belongs to an uncommitted conflict fork, both documents in
/// the pair are persisted atomically via CommitFork.
fn Workspace::persist_doc(self : Self, doc : Doc, ids~ : IdGen) -> Transition {
  if self.pending_fork_for(doc.id) is Some(fork) {
    return self
      .with_doc(doc)
      .commit_fork_pair(fork.original_id, fork.recovery_id, ids~)
  }
  let req_id = self.next_req_id
  let replica = self.stage_replica(doc, ids~)
  let next_doc = { ..doc, replica, save: Saving(req_id), }
  let next = { ..self.with_doc(next_doc), next_req_id: req_id + 1, }
  Transition::of(next, io=[SaveDoc(req_id, next_doc)])
}

///|
/// Persist a document to local storage without staging a new sync operation
/// (used for remote-open commits and explicit state resets).
/// Preserves atomic pairing if the document belongs to an uncommitted fork.
fn Workspace::persist_raw(self : Self, doc : Doc) -> Transition {
  if self.pending_fork_for(doc.id) is Some(fork) {
    return self
      .with_doc(doc)
      .commit_fork_pair(fork.original_id, fork.recovery_id)
  }
  let req_id = self.next_req_id
  let next_doc = { ..doc, save: Saving(req_id), }
  let next = { ..self.with_doc(next_doc), next_req_id: req_id + 1, }
  Transition::of(next, io=[SaveDoc(req_id, next_doc)])
}

///|
/// Whether `id` is already occupied in local docs (including tombstones) or the
/// remote catalog.
pub fn Workspace::contains_id(self : Self, id : DocumentId) -> Bool {
  self.docs.contains(id) || self.remote_catalog.contains(id)
}

///|
/// Create a new live local document with initial text and schedule an autosave.
/// Returns `None` if `id` is already present in local docs or the remote catalog.
pub fn Workspace::create_doc(
  self : Self,
  id : DocumentId,
  text : String,
  now : ChangeTime,
) -> Transition? {
  if self.contains_id(id) {
    return None
  }
  let doc : Doc = {
    id,
    text,
    saved_text: None,
    changed_at: now,
    replica: None,
    save: Dirty,
    lifecycle: Live,
    edit_seq: 1,
  }
  Some(Transition::of(self.with_doc(doc), io=[ScheduleAutosave(id, 1)]))
}

///|
/// Create a new live local document and persist it to local storage immediately.
/// Returns `None` if `id` is already present in local docs or the remote catalog.
pub fn Workspace::import_doc(
  self : Self,
  id : DocumentId,
  text : String,
  now : ChangeTime,
  ids~ : IdGen,
) -> Transition? {
  if self.contains_id(id) {
    return None
  }
  let doc : Doc = {
    id,
    text,
    saved_text: None,
    changed_at: now,
    replica: None,
    save: Dirty,
    lifecycle: Live,
    edit_seq: 0,
  }
  Some(self.persist_doc(doc, ids~))
}

///|
pub fn Workspace::edit(
  self : Self,
  id : DocumentId,
  text : String,
  now : ChangeTime,
) -> Transition {
  guard self.docs.get(id) is Some(doc) && doc.lifecycle is Live else {
    return Transition::pure(self)
  }
  if doc.text == text {
    return Transition::pure(self)
  }
  let replica = match doc.replica {
    None => None
    Some(rep) => {
      let phase : SyncPhase = match rep.phase {
        UpdateAvailable(remote) => Diverged(remote)
        Staging(_) => Ready
        RetryWait(None) if rep.baseline.text() == Some(text) => Ready
        Paused(DocumentTooLarge) => Ready
        Paused(RevisionLimitReached) => Paused(RevisionLimitReached)
        other => other
      }
      Some({ ..rep, phase, })
    }
  }
  // Storing it is also what sends it.
  let unsent = replica is Some({ phase: Ready | RetryWait(None), baseline, .. }) &&
    baseline.text() != Some(text)
  if doc.saved_text == Some(text) &&
    (doc.save is Dirty || doc.save is SaveFailed) &&
    !unsent {
    let next_doc = {
      ..doc,
      text,
      changed_at: now,
      replica,
      save: Saved,
      edit_seq: doc.edit_seq + 1,
    }
    return Transition::pure(self.with_doc(next_doc))
  }
  let next_seq = doc.edit_seq + 1
  let next_doc = {
    ..doc,
    text,
    changed_at: now,
    replica,
    save: Dirty,
    edit_seq: next_seq,
  }
  Transition::of(self.with_doc(next_doc), io=[ScheduleAutosave(id, next_seq)])
}

///|
fn Workspace::autosave_elapsed(
  self : Self,
  id : DocumentId,
  seq? : Int32,
  ids~ : IdGen,
) -> Transition {
  guard self.docs.get(id) is Some(doc) &&
    doc.lifecycle is Live &&
    doc.save is Dirty else {
    return Transition::pure(self)
  }
  if seq is Some(expected) && doc.edit_seq != expected {
    return Transition::pure(self)
  }
  self.persist_doc(doc, ids~)
}

///|
pub fn Workspace::flush_all(self : Self, ids~ : IdGen) -> Transition {
  let mut state = self
  let io : Array[IoEffect] = []
  let events : Array[Event] = []
  for id, _ in self.docs {
    guard state.docs.get(id) is Some(doc) else { continue }
    if doc.lifecycle is (Live | Tombstone) &&
      (doc.save is Dirty || doc.save is SaveFailed) {
      let tr = state.persist_doc(doc, ids~)
      state = tr.workspace
      io.append(tr.io)
      events.append(tr.events)
    }
  }
  { workspace: state, io, events, }
}

///|
pub fn Workspace::retry_save(
  self : Self,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  guard self.docs.get(id) is Some(doc) &&
    doc.lifecycle is Live &&
    doc.save is SaveFailed else {
    return Transition::pure(self)
  }
  self.persist_doc(doc, ids~)
}

///|
/// Promote a WAL-committed Staging operation to Sending (and emit Deliver)
/// when its account is active, or hold it in RetryWait otherwise.
fn Workspace::promote_staged(
  self : Self,
  doc : Doc,
  rep : Replica,
  op : PendingOp,
) -> Transition {
  if self.current_account() == Some(rep.account) {
    let sending = { ..doc, replica: Some({ ..rep, phase: Sending(op), }), }
    Transition::of(self.with_doc(sending), io=[Deliver(rep.account, doc.id, op)])
  } else {
    let waiting = {
      ..doc,
      replica: Some({ ..rep, phase: RetryWait(Some(op)), }),
    }
    Transition::pure(self.with_doc(waiting))
  }
}

///|
fn Workspace::save_completed(
  self : Self,
  req_id : Int32,
  id : DocumentId,
  ok : Bool,
  ids~ : IdGen,
) -> Transition {
  guard self.docs.get(id) is Some(doc) else { return Transition::pure(self) }
  if self.remote_open is Committing(cid, creq) && cid == id && creq == req_id {
    if ok {
      let saved_doc = { ..doc, save: Saved, saved_text: Some(doc.text), }
      let next = { ..self.with_doc(saved_doc), remote_open: Idle, }
      let tr = next.maybe_deliver(saved_doc, ids~)
      let events = tr.events.copy()
      events.push(RemoteOpened(id))
      return { workspace: tr.workspace, io: tr.io, events, }
    } else {
      return Transition::pure({
        ..self.without_doc(id),
        remote_open: Failed(id),
      })
    }
  }
  match doc.save {
    Saving(active) if active == req_id =>
      if ok {
        let saved_doc = { ..doc, save: Saved, saved_text: Some(doc.text), }
        match (saved_doc.lifecycle, saved_doc.replica) {
          (
            DeletingLocal,
            Some({ phase: Staging({ content: Delete, .. } as op), .. } as rep),
          ) =>
            self.promote_staged({ ..saved_doc, lifecycle: Tombstone, }, rep, op)
          (DeletingLocal, Some(_)) => {
            let deleted = { ..saved_doc, lifecycle: Tombstone, }
            self.with_doc(deleted).maybe_deliver(deleted, ids~)
          }
          (DeletingLocal, None) => {
            let del_req = self.next_req_id
            let next = { ..self.with_doc(saved_doc), next_req_id: del_req + 1, }
            Transition::of(next, io=[
              DeleteDoc(del_req, id, saved_doc.account()),
            ])
          }
          (
            Tombstone,
            Some({ phase: Staging({ content: Delete, .. } as op), .. } as rep),
          )
          | (
            Live,
            Some(
              { phase: Staging({ content: Save(_, _), .. } as op), .. } as rep,
            ),
          ) => self.promote_staged(saved_doc, rep, op)
          _ => self.with_doc(saved_doc).maybe_deliver(saved_doc, ids~)
        }
      } else if doc.lifecycle is DeletingLocal {
        let restored_save : SaveState = if doc.saved_text == Some(doc.text) {
          Saved
        } else {
          SaveFailed
        }
        let restored = {
          ..doc,
          lifecycle: Live,
          replica: cancel_staging(doc.replica),
          save: restored_save,
        }
        let tr = self.with_doc(restored).maybe_deliver(restored, ids~)
        { ..tr, events: [DeleteSaveFailed(id), ..tr.events], }
      } else {
        let failed = {
          ..doc,
          replica: cancel_staging(doc.replica),
          save: SaveFailed,
        }
        Transition::pure(self.with_doc(failed))
      }
    // An earlier write finished after the text changed again, possibly back to
    // what was stored before that write.
    Dirty | Saved if ok && doc.lifecycle is Live => {
      let cleaned = {
        ..doc,
        replica: cancel_staging(doc.replica),
        saved_text: None,
      }
      self.with_doc(cleaned).persist_doc(cleaned, ids~)
    }
    // The device has the text of an earlier write now, whatever that was.
    Saving(_) if ok =>
      Transition::pure(self.with_doc({ ..doc, saved_text: None, }))
    _ => Transition::pure(self)
  }
}

///|
fn Workspace::fork_committed(
  self : Self,
  req_id : Int32,
  original_id : DocumentId,
  recovery_id : DocumentId,
  ok : Bool,
  ids~ : IdGen,
) -> Transition {
  guard self.find_pending_fork(original_id, recovery_id) is Some(fork) &&
    fork.in_flight == Some(req_id) else {
    return Transition::pure(self)
  }
  let base = if ok {
    self.without_pending_fork(original_id, recovery_id)
  } else {
    self.with_pending_fork({ ..fork, in_flight: None, })
  }
  let tr1 = base.save_completed(req_id, recovery_id, ok, ids~)
  let tr2 = tr1.workspace.save_completed(req_id, original_id, ok, ids~)
  let io : Array[IoEffect] = []
  io.append(tr1.io)
  io.append(tr2.io)
  let events : Array[Event] = []
  events.append(tr1.events)
  events.append(tr2.events)
  { workspace: tr2.workspace, io, events, }
}

///|
pub fn Workspace::delete(
  self : Self,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  guard self.docs.get(id) is Some(doc) && doc.lifecycle is Live else {
    return Transition::pure(self)
  }
  match doc.replica {
    Some(rep) => {
      let phase : SyncPhase = match rep.phase {
        Sending(_) | RetryWait(_) => rep.phase
        _ => Ready
      }
      let deleting_doc = {
        ..doc,
        lifecycle: DeletingLocal,
        replica: Some({ ..rep, phase, }),
      }
      self.persist_doc(deleting_doc, ids~)
    }
    None => {
      let deleting_doc = { ..doc, lifecycle: DeletingLocal, }
      let req_id = self.next_req_id
      let next = { ..self.with_doc(deleting_doc), next_req_id: req_id + 1, }
      Transition::of(next, io=[DeleteDoc(req_id, id, None)])
    }
  }
}

///|
fn Workspace::delete_completed(
  self : Self,
  _req_id : Int32,
  id : DocumentId,
  ok : Bool,
) -> Workspace {
  guard self.docs.get(id) is Some(doc) && doc.is_deleting() else { return self }
  if ok {
    self.without_doc(id)
  } else if doc.lifecycle is DeletingLocal {
    let restored_save : SaveState = if doc.saved_text == Some(doc.text) {
      Saved
    } else {
      doc.save
    }
    self.with_doc({ ..doc, lifecycle: Live, save: restored_save, })
  } else {
    self
  }
}
