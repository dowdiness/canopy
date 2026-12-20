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
  if self.remote_open is Committing(cid, creq) && cid == id && creq == req_id {
    if ok {
      let saved_doc = { ..doc, save: Saved, saved_text: Some(doc.text), }
      let next = { ..self.with_doc(saved_doc), remote_open: Idle, }
      return next.maybe_deliver(saved_doc)
    } else {
      return ({ ..self.without_doc(id), remote_open: Failed(id), }, [])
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
pub fn Workspace::discard_ephemeral(self : Self, id : DocumentId) -> Workspace {
  match self.docs.get(id) {
    Some(doc) if doc.ephemeral && doc.text == "" => self.without_doc(id)
    _ => self
  }
}
