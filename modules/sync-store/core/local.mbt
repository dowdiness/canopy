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
            (Present(rev, _, _), Ready | RetryWait(None)) =>
              match BaseRevision::from_saved(rev) {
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
        Draft | Live =>
          match rep.phase {
            Ready if rep.baseline.text() != Some(doc.text) => {
              let base_rev = match rep.baseline.revision() {
                None => Some(BaseRevision::zero())
                Some(rev) => BaseRevision::from_saved(rev)
              }
              match base_rev {
                Some(base_revision) => {
                  let op : PendingOp = {
                    id: (ids.operation_id)(),
                    base_revision,
                    content: Save(doc.text, doc.changed_at),
                  }
                  Some({ ..rep, phase: Staging(op), })
                }
                None => Some(rep)
              }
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
/// Persist a document to IndexedDB immediately, staging any ready sync
/// operation into the same write (Write-Ahead Log).
fn Workspace::persist_doc(
  self : Self,
  doc : Doc,
  ids~ : IdGen,
) -> (Workspace, Array[Effect]) {
  let req_id = self.next_req_id
  let lifecycle : DocLifecycle = match doc.lifecycle {
    Draft => Live
    other => other
  }
  let candidate = { ..doc, lifecycle, }
  let replica = self.stage_replica(candidate, ids~)
  let next_doc = { ..candidate, replica, save: Saving(req_id), }
  let next = { ..self.with_doc(next_doc), next_req_id: req_id + 1, }
  (next, [SaveDoc(req_id, next_doc)])
}

///|
/// Persist a document to IndexedDB without staging a new sync operation
/// (used for remote-open commits and explicit state resets).
fn Workspace::persist_raw(self : Self, doc : Doc) -> (Workspace, Array[Effect]) {
  let req_id = self.next_req_id
  let lifecycle : DocLifecycle = match doc.lifecycle {
    Draft => Live
    other => other
  }
  let next_doc = { ..doc, lifecycle, save: Saving(req_id), }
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
    replica: None,
    save: Saved,
    lifecycle: Draft,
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
  ids~ : IdGen,
) -> (Workspace, Array[Effect]) {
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
  self.persist_doc(doc, ids~)
}

///|
pub fn Workspace::edit(
  self : Self,
  id : DocumentId,
  text : String,
  now : ChangeTime,
) -> (Workspace, Array[Effect]) {
  guard self.docs.get(id) is Some(doc) && doc.lifecycle is (Draft | Live) else {
    return (self, [])
  }
  if doc.text == text {
    return (self, [])
  }
  let replica = match doc.replica {
    None => None
    Some(rep) => {
      let phase : SyncPhase = match rep.phase {
        UpdateAvailable(remote) => Diverged(remote)
        Staging(_) => Ready
        RetryWait(_) =>
          if rep.baseline.text() == Some(text) {
            Ready
          } else {
            RetryWait(None)
          }
        PausedTooLarge => Ready
        other => other
      }
      Some({ ..rep, phase, })
    }
  }
  if doc.saved_text == Some(text) &&
    (doc.save is Dirty || doc.save is SaveFailed) {
    let next_doc = {
      ..doc,
      text,
      changed_at: now,
      replica,
      save: Saved,
      lifecycle: Live,
      edit_seq: doc.edit_seq + 1,
    }
    return (self.with_doc(next_doc), [])
  }
  let next_doc = {
    ..doc,
    text,
    changed_at: now,
    replica,
    save: Dirty,
    lifecycle: Live,
    edit_seq: doc.edit_seq + 1,
  }
  (self.with_doc(next_doc), [ScheduleAutosave(id)])
}

///|
pub fn Workspace::autosave_elapsed(
  self : Self,
  id : DocumentId,
  seq? : Int32,
  ids~ : IdGen,
) -> (Workspace, Array[Effect]) {
  guard self.docs.get(id) is Some(doc) &&
    doc.lifecycle is Live &&
    doc.save is Dirty else {
    return (self, [])
  }
  if seq is Some(expected) && doc.edit_seq != expected {
    return (self, [])
  }
  self.persist_doc(doc, ids~)
}

///|
pub fn Workspace::flush_all(
  self : Self,
  ids~ : IdGen,
) -> (Workspace, Array[Effect]) {
  let mut state = self
  let effects : Array[Effect] = []
  for _, doc in self.docs {
    if doc.lifecycle is Live && (doc.save is Dirty || doc.save is SaveFailed) {
      let (next, eff) = state.persist_doc(doc, ids~)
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
  ids~ : IdGen,
) -> (Workspace, Array[Effect]) {
  guard self.docs.get(id) is Some(doc) &&
    doc.lifecycle is Live &&
    doc.save is SaveFailed else {
    return (self, [])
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
) -> (Workspace, Array[Effect]) {
  if self.current_account() == Some(rep.account) {
    let sending = { ..doc, replica: Some({ ..rep, phase: Sending(op), }), }
    (self.with_doc(sending), [Deliver(rep.account, doc.id, op)])
  } else {
    let waiting = {
      ..doc,
      replica: Some({ ..rep, phase: RetryWait(Some(op)), }),
    }
    (self.with_doc(waiting), [])
  }
}

///|
pub fn Workspace::save_completed(
  self : Self,
  req_id : Int32,
  id : DocumentId,
  ok : Bool,
  ids~ : IdGen,
) -> (Workspace, Array[Effect]) {
  guard self.docs.get(id) is Some(doc) else { return (self, []) }
  if self.remote_open is Committing(cid, creq) && cid == id && creq == req_id {
    if ok {
      let saved_doc = { ..doc, save: Saved, saved_text: Some(doc.text), }
      let next = { ..self.with_doc(saved_doc), remote_open: Idle, }
      let (delivered, effs) = next.maybe_deliver(saved_doc, ids~)
      effs.push(RemoteOpened(id))
      return (delivered, effs)
    } else {
      return ({ ..self.without_doc(id), remote_open: Failed(id), }, [])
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
          (DeletingLocal, _) => {
            let del_req = self.next_req_id
            let next = { ..self.with_doc(saved_doc), next_req_id: del_req + 1, }
            (next, [DeleteDoc(del_req, id)])
          }
          (
            Tombstone,
            Some({ phase: Staging({ content: Delete, .. } as op), .. } as rep),
          )
          | (
            Draft
            | Live,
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
        (self.with_doc(restored), [DeleteSaveFailed(id)])
      } else {
        let failed = {
          ..doc,
          replica: cancel_staging(doc.replica),
          save: SaveFailed,
        }
        (self.with_doc(failed), [])
      }
    Dirty if ok => {
      let cleaned = { ..doc, replica: cancel_staging(doc.replica), }
      self.with_doc(cleaned).persist_doc(cleaned, ids~)
    }
    _ => (self, [])
  }
}

///|
pub fn Workspace::delete(
  self : Self,
  id : DocumentId,
  ids~ : IdGen,
) -> (Workspace, Array[Effect]) {
  guard self.docs.get(id) is Some(doc) && doc.lifecycle is (Draft | Live) else {
    return (self, [])
  }
  if doc.lifecycle is Draft {
    return (self.without_doc(id), [])
  }
  match doc.replica {
    Some(rep) => {
      let deleting_doc = {
        ..doc,
        lifecycle: DeletingLocal,
        replica: Some({ ..rep, phase: Ready, }),
      }
      self.persist_doc(deleting_doc, ids~)
    }
    None => {
      let deleting_doc = { ..doc, lifecycle: DeletingLocal, }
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

///|
pub fn Workspace::discard_ephemeral(self : Self, id : DocumentId) -> Workspace {
  match self.docs.get(id) {
    Some(doc) if doc.lifecycle is Draft && doc.text == "" =>
      self.without_doc(id)
    _ => self
  }
}
