///|
/// Compare the copies of a document and start what follows: at most one write and
/// one request. Nothing else starts them. Tell if this gives the person another
/// text than `before`.
fn Workspace::advance(
  self : Workspace,
  id : DocumentId,
  ids~ : IdGen,
  before~ : Doc = self.doc(id),
) -> Transition {
  let state = self.keep_downloaded(id).compare(id)
  Transition::of(state, events=state.doc(id).told_after(before))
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
  self.with_doc({ ..doc, wanted: Some(record), untouched: Some(record), })
}

///|
/// Take over what the cloud has, if that needs no decision of the person. Until
/// the answer to a change, that change may be a part of it.
fn Workspace::compare(self : Workspace, id : DocumentId) -> Workspace {
  let doc = self.doc(id)
  guard self.account_for(doc) is Some(_) &&
    doc.wanted is Some(record) &&
    record.pending() is None &&
    doc.typing is None &&
    // What is being written is not what the text would be compared with then.
    !(doc.writing is Running(_)) &&
    // A deletion that cannot be stored is undone.
    doc.is_deleting() == doc.is_tombstone() &&
    doc.is_behind() &&
    doc.cloud is Read(cloud) else {
    return self
  }
  let wanted = record.compared_with(cloud)
  let untouched = match (cloud, doc.untouched) {
    _ if wanted.baseline() == record.baseline() => doc.untouched
    // Both are changed in the same way.
    (Present(_, theirs, _, ..), Some(untouched)) if wanted.deleting ==
      record.deleting => {
      let base = record.baseline().text()
      Some({ ..untouched, text: merge(base~, mine=untouched.text, theirs~), })
    }
    (Present(_, text, _, ..), _) => Some({ ..wanted, text, })
    _ => doc.untouched
  }
  self.with_doc({ ..doc, wanted: Some(wanted), untouched, })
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
  if record != doc.stored || doc.stale {
    if doc.writing == Failed(record) && !doc.stale {
      return Transition::pure(self.with_doc(doc))
    }
    return Transition::of(
      self.with_doc({ ..doc, writing: Running(record), stale: false, }),
      io=[Write(id, expected=doc.stored, record~)],
    )
  }
  // It was deleted before it was ever stored.
  if record is None && doc.wanted is Some(_) {
    return Transition::pure(
      self.with_doc({ ..doc, wanted: None, writing: Idle, }),
    )
  }
  Transition::pure(self)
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
