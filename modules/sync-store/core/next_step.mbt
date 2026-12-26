///|
/// Start whatever the facts about a document ask for next: at most one local
/// write and one request. Nothing else starts them, except opening a document
/// that only the cloud has.
fn Workspace::advance(
  self : Workspace,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  let stored = self.advance_storage(id, ids~)
  let requested = stored.workspace.advance_cloud(id)
  { ..requested, io: [..stored.io, ..requested.io], }
}

///|
fn Workspace::advance_all(self : Workspace, ids~ : IdGen) -> Transition {
  let mut state = self
  let io : Array[IoEffect] = []
  for id, _ in self.docs {
    let transition = state.advance(id, ids~)
    state = transition.workspace
    io.append(transition.io)
  }
  Transition::of(state, io~)
}

///|
/// A document of the active account that is not waiting for the network.
fn Workspace::can_request(self : Workspace, doc : Doc) -> Bool {
  doc.account() is Some(account) &&
  self.current_account() == Some(account) &&
  !doc.requesting &&
  !doc.offline
}

///|
fn Workspace::advance_storage(
  self : Workspace,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  guard self.docs.get(id) is Some(doc) &&
    doc.writing is None &&
    !doc.write_failed else {
    return Transition::pure(self)
  }
  let request = self.next_req_id
  if doc.is_gone() {
    let removing = { ..doc, writing: Some({ request, record: None, }), }
    // It may still be stored as it was before it belonged to the account.
    let account = doc.stored
      .bind(stored => stored.replica)
      .map(replica => replica.account)
    return Transition::of(
      { ..self.with_doc(removing), next_req_id: request + 1, },
      io=[DeleteDoc(request, id, account)],
    )
  }
  if self.unsaved_recovery(id) is Some((recovery, original)) {
    guard [recovery, original]
      .iter()
      .all(doc => doc.writing is None && !doc.typing && !doc.write_failed) else {
      return Transition::pure(self)
    }
    return Transition::of(
      {
        ..self
        .with_doc(recovery.writing(request))
        .with_doc(original.writing(request)),
        next_req_id: request + 1,
      },
      io=[CommitFork(request, recovery.record(), original.record())],
    )
  }
  guard !doc.typing else { return Transition::pure(self) }
  let doc = if self.can_request(doc) &&
    doc.next_change() is Some((base_revision, content)) {
    doc.with_pending(
      Some({ id: (ids.operation_id)(), base_revision, content, }),
    )
  } else {
    doc
  }
  let record = doc.record()
  guard doc.stored != Some(record) else { return Transition::pure(self) }
  Transition::of(
    { ..self.with_doc(doc.writing(request)), next_req_id: request + 1, },
    io=[SaveDoc(request, record)],
  )
}

///|
fn Workspace::advance_cloud(self : Workspace, id : DocumentId) -> Transition {
  guard self.docs.get(id) is Some(doc) &&
    doc.replica is Some({ account, pending, .. }) &&
    self.can_request(doc) else {
    return Transition::pure(self)
  }
  let request : IoEffect = match pending {
    // A change is stored before it is sent, so that a restart sends the same.
    Some(operation) if doc.stored
      is Some({ replica: Some({ pending: Some(stored), .. }), .. }) &&
      stored == operation => Deliver(account, id, operation)
    // Until the answer to a change, it may or may not be in the cloud, so the
    // text there could not be judged.
    None if doc.must_read && self.can_judge_cloud(doc) =>
      FetchRemote(account, id, None)
    _ => return Transition::pure(self)
  }
  Transition::of(self.with_doc({ ..doc, requesting: true, }), io=[request])
}

///|
/// Whether a read is of use now. It is asked before the read and at its answer:
/// not after signing out, and not before an earlier conflict is stored.
fn Workspace::can_judge_cloud(self : Workspace, doc : Doc) -> Bool {
  self.current_account() == doc.account() &&
  self.unsaved_recovery(doc.id) is None
}
