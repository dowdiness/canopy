///|
pub fn Workspace::link_to_account(
  self : Self,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  guard self.current_account() is Some(account) &&
    self.docs.get(id) is Some(doc) &&
    doc.replica is None &&
    !doc.deleting else {
    return Transition::pure(self)
  }
  self.continue_with(
    { ..doc, replica: Some({ account, baseline: Missing, pending: None, }), },
    ids~,
  )
}

///|
pub fn Workspace::retry_account(self : Self) -> Transition {
  match self.session {
    SessionUnavailable | SignedOut => self.check_account()
    SignedIn(acc, _) if self.catalog_status is Unavailable =>
      Transition::of({ ..self, catalog_status: Loading, }, io=[Discover(acc)])
    _ => Transition::pure(self)
  }
}

///|
fn Workspace::check_account(self : Workspace) -> Transition {
  Transition::of({ ..self, session: Checking, }, io=[ResolveAccount])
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
      { ..self.clear_remote_open(), rechecking: false, }.check_account()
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
    SignedOut => Transition::pure({ ..self.signed_out(), rechecking: false, })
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
      let state = {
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
      let transition = state.update_docs(Doc::retried).advance_all(ids~)
      { ..transition, io: [Discover(acc), ..transition.io], }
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
        self.signed_out()
      } else {
        { ..self, session: SignOutFailed(acc, name), }
      }
    _ => self
  }
}

///|
fn Workspace::signed_out(self : Workspace) -> Workspace {
  {
    ..self.clear_remote_open(),
    session: SignedOut,
    remote_catalog: Map([]),
    catalog_status: Idle,
  }
}

///|
fn Workspace::discovery_completed(
  self : Self,
  account : AccountId,
  result : DiscoveryResult,
  ids~ : IdGen,
) -> Transition {
  guard self.current_account() == Some(account) else {
    return Transition::pure(self)
  }
  match result {
    AccountChanged => self.check_account()
    Unavailable => Transition::pure({ ..self, catalog_status: Unavailable, })
    Discovered(entries) => {
      let remote_catalog : Map[DocumentId, RemoteEntry] = Map([])
      for entry in entries {
        remote_catalog[entry.document_id()] = entry
      }
      let state = { ..self, remote_catalog, catalog_status: Ready, }
      // What is being opened is no longer the latest.
      let opening = if state.remote_open is Committing(record, _) &&
        Doc::from_stored(record).is_behind(remote_catalog) {
        // `open_remote` leaves an attempt that is under way alone.
        { ..state, remote_open: Idle, }.open_remote(record.id)
      } else {
        Transition::pure(state)
      }
      let transition = opening.workspace.notice_revisions().advance_all(ids~)
      { ..transition, io: [..opening.io, ..transition.io], }
    }
  }
}

///|
fn Doc::is_behind(self : Doc, catalog : Map[DocumentId, RemoteEntry]) -> Bool {
  catalog.get(self.id) is Some(entry) && !self.knows(entry.revision())
}

///|
/// Documents of which the list shows a newer revision have to be read.
fn Workspace::notice_revisions(self : Workspace) -> Workspace {
  self.update_docs(doc => {
    if doc.is_behind(self.remote_catalog) {
      { ..doc, must_read: true, }
    } else {
      doc
    }
  })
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
    doc.account() == Some(account) &&
    doc.requesting &&
    doc.pending() is Some(op) &&
    op.id == op_id else {
    return Transition::pure(self)
  }
  let answered = { ..doc.with_pending(None), requesting: false, }
  let next = match (result, op.content) {
    (Acknowledged(revision), Save(text, changed_at)) =>
      answered.with_baseline(Present(revision, text, changed_at))
    (Acknowledged(revision), Delete) =>
      { ..answered, newer: Some(Deleted(revision)), }
    (RevisionConflict, _) => { ..answered, must_read: true, }
    (DocumentTooLarge, Save(text, _)) =>
      { ..answered, refused_text: Some(text), }
    (DocumentTooLarge, Delete) | (OperationRejected | AccountChanged, _) =>
      answered
    (Unavailable, _) => { ..doc, requesting: false, offline: true, }
  }
  self
  .with_doc(next)
  .answered(account, id, account_changed=result is AccountChanged, ids~)
}

///|
/// Continue after an answer about a document of `account`.
fn Workspace::answered(
  self : Workspace,
  account : AccountId,
  id : DocumentId,
  account_changed~ : Bool,
  ids~ : IdGen,
) -> Transition {
  // An answer to an account that was left earlier says nothing about this one.
  if !account_changed || self.current_account() != Some(account) {
    return self.advance(id, ids~)
  }
  let checking = self.check_account()
  let transition = checking.workspace.advance(id, ids~)
  { ..transition, io: [..transition.io, ..checking.io], }
}

///|
fn Workspace::document_fetched(
  self : Workspace,
  account : AccountId,
  id : DocumentId,
  result : RemoteResult,
  ids~ : IdGen,
) -> Transition {
  guard self.docs.get(id) is Some(doc) &&
    doc.account() == Some(account) &&
    doc.requesting &&
    doc.pending() is None else {
    return Transition::pure(self)
  }
  let doc = { ..doc, requesting: false, }
  match result {
    Found(remote) if self.can_judge_cloud(doc) =>
      match doc.read(remote) {
        Same(next) => self.with_doc(next).advance(id, ids~)
        Conflict(next) => {
          let recovery_id = (ids.document_id)()
          let recovery = Doc::unsaved(recovery_id, doc.text, doc.changed_at)
          let state = self
            .with_doc(recovery)
            .with_doc(next)
            .with_recovery(id, recovery_id)
          { ..state.advance(id, ids~), events: [Forked(id, recovery_id)], }
        }
      }
    Found(_) => self.with_doc(doc).advance(id, ids~)
    Unavailable => Transition::pure(self.with_doc({ ..doc, offline: true, }))
    AccountChanged =>
      self.with_doc(doc).answered(account, id, account_changed=true, ids~)
  }
}

///|
pub fn Workspace::accept_remote(
  self : Self,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  guard self.docs.get(id) is Some(doc) &&
    !doc.deleting &&
    doc.newer is Some(remote) else {
    return Transition::pure(self)
  }
  let accepted = match remote {
    Present(revision, text, changed_at, ..) =>
      {
        ..doc.with_baseline(Present(revision, text, changed_at)),
        text,
        changed_at,
        newer: None,
      }
    Deleted(_) | Missing => { ..doc, deleting: true, }
  }
  self.continue_with(accepted, ids~)
}

///|
pub fn Workspace::retry_sync(
  self : Self,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  guard self.docs.get(id) is Some(doc) && doc.offline else {
    return Transition::pure(self)
  }
  self.continue_with(doc, ids~)
}
