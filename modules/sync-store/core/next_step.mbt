///|
/// Compare the copies of a document and start what follows: at most one write and
/// one request. Nothing else starts them.
fn Workspace::advance(
  self : Workspace,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  let compared = self.keep_downloaded(id).compare(id, ids~)
  guard compared.workspace.unsaved_recovery(id) is None else { return compared }
  compared
  .and_then(state => state.write(id, ids~))
  .and_then(state => state.ask(id))
}

///|
fn Workspace::advance_each(
  self : Workspace,
  documents : Array[DocumentId],
  ids~ : IdGen,
) -> Transition {
  documents
  .iter()
  .fold(init=Transition::pure(self), (transition, id) => {
    transition.and_then(state => state.advance(id, ids~))
  })
}

///|
fn Workspace::advance_all(self : Workspace, ids~ : IdGen) -> Transition {
  self.advance_each(self.docs.keys().collect(), ids~)
}

///|
/// The recovery document that has to be stored before this document may change
/// anywhere.
fn Workspace::unsaved_recovery(
  self : Workspace,
  id : DocumentId,
) -> DocumentId? {
  self.doc(id).waits_for.filter(recovery => {
    let { wanted, stored, .. } = self.doc(recovery)
    wanted is Some(_) && stored is None
  })
}

///|
/// The account that may be asked about this document now.
fn Workspace::account_for(self : Workspace, doc : Doc) -> AccountId? {
  self.current_account().filter(account => doc.account() == Some(account))
}

///|
/// A text that was read for the first time is a document of this device from now on.
fn Workspace::keep_downloaded(self : Workspace, id : DocumentId) -> Workspace {
  let doc = self.doc(id)
  guard doc.wanted is None &&
    self.current_account() is Some(account) &&
    doc.cloud is Read(Present(revision, text, changed_at, ..)) else {
    return self
  }
  let baseline = Baseline::Present(revision, text, changed_at)
  let record = {
    ..Record::on_device(id, text, changed_at),
    replica: Some({ account, baseline, pending: None, }),
  }
  self.with_doc({ ..doc, wanted: Some(record), })
}

///|
fn Workspace::compare(
  self : Workspace,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  let doc = self.doc(id)
  guard self.account_for(doc) is Some(_) &&
    doc.wanted is Some(record) &&
    doc.typing is None &&
    // A deletion that cannot be stored is undone.
    doc.is_deleting() == doc.is_tombstone() &&
    doc.is_behind() &&
    doc.cloud is Read(cloud) else {
    return Transition::pure(self)
  }
  match record.compare_with(cloud) {
    Same(record) =>
      Transition::pure(self.with_doc({ ..doc, wanted: Some(record), }))
    Conflict(original) => {
      let recovery = (ids.document_id)()
      let state = self
        .with_doc(Doc::unsaved(recovery, record.text, record.changed_at))
        .with_doc({ ..doc, wanted: Some(original), waits_for: Some(recovery), })
      Transition::of(state, events=[Forked(id, recovery)]).and_then(state => {
        state.advance(recovery, ids~)
      })
    }
  }
}

///|
/// Decide what to send, and store what the person has. A change is part of the
/// record before it is sent, so that a restart sends the same.
fn Workspace::write(
  self : Workspace,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  let doc = self.doc(id)
  guard doc.typing is None && !(doc.writing is Running(_)) else {
    return Transition::pure(self)
  }
  let doc = if doc.wanted is Some(record) &&
    record.pending() is None &&
    doc.writing is Idle &&
    self.account_for(doc) is Some(_) &&
    doc.next_change() is Some(change) {
    let operation : Operation = { id: (ids.operation_id)(), change, }
    { ..doc, wanted: Some(record.with_pending(Some(operation))), }
  } else {
    doc
  }
  let record = doc.to_store()
  if record != doc.stored {
    if doc.writing == Failed(record) {
      return Transition::pure(self.with_doc(doc))
    }
    return Transition::of(self.with_doc({ ..doc, writing: Running(record), }), io=[
      Write(id, record),
    ])
  }
  // It was deleted before it was ever stored.
  if record is None && doc.wanted is Some(_) {
    let state = self.with_doc({ ..doc, wanted: None, writing: Idle, })
    let events = if self.is_listed(id) { [Event::Deleted(id)] } else { [] }
    return Transition::of(state, events~).and_then(state => {
      state.advance_each(state.waiting_for(id), ids~)
    })
  }
  Transition::pure(self)
}

///|
/// The documents that wait until this one is stored.
fn Workspace::waiting_for(
  self : Workspace,
  id : DocumentId,
) -> Array[DocumentId] {
  self.docs
  .values()
  .filter(doc => doc.waits_for == Some(id))
  .map(doc => doc.id)
  .collect()
}

///|
fn Workspace::ask(self : Workspace, id : DocumentId) -> Transition {
  let doc = self.doc(id)
  guard doc.asking is Idle && self.account_for(doc) is Some(account) else {
    return Transition::pure(self)
  }
  match doc.wanted.bind(Record::pending) {
    Some(operation) if doc.stored.bind(Record::pending) == Some(operation) =>
      self.request(id, number => Send(account, id, operation, number))
    // Until the answer to a change, it may or may not be in the cloud, so the
    // text there could not be compared.
    None if doc.is_behind() && !(doc.cloud is Read(_)) =>
      self.request(id, number => Read(account, id, number))
    _ => Transition::pure(self)
  }
}

///|
fn Workspace::request(
  self : Workspace,
  id : DocumentId,
  effect : (Int32) -> IoEffect,
) -> Transition {
  let number = self.next_number
  let state = self.with_doc({ ..self.doc(id), asking: Running(number), })
  Transition::of({ ..state, next_number: number + 1, }, io=[effect(number)])
}
