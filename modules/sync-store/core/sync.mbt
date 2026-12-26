///|
pub fn Workspace::link_to_account(
  self : Self,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  guard self.current_account() is Some(account) &&
    self.find(id) is Some(doc) &&
    doc.wanted is Some({ replica: None, deleting: false, .. } as record) else {
    return Transition::pure(self)
  }
  let replica = Some({ account, baseline: Missing, pending: None, })
  let wanted = Some({ ..record, replica, })
  self.with_doc({ ..doc, wanted, }).retry(id, ids~)
}

///|
pub fn Workspace::retry_account(self : Self) -> Transition {
  match self.session {
    SessionUnavailable | SignedOut => self.check_account()
    SignedIn(account, _, ..) if self.catalog_status is Unavailable =>
      Transition::of({ ..self, catalog_status: Loading, }, io=[
        Discover(account),
      ])
    _ => Transition::pure(self)
  }
}

///|
fn Workspace::check_account(self : Workspace) -> Transition {
  self.cancel_open().ask_account(check => Checking(check))
}

///|
fn Workspace::ask_account(
  self : Workspace,
  session : (Int32) -> Session,
) -> Transition {
  let check = self.next_number
  let state = { ..self, session: session(check), next_number: check + 1, }
  Transition::of(state, io=[ResolveAccount(check)])
}

///|
/// Look again who is signed in, while the documents stay on the screen.
pub fn Workspace::recheck_account(self : Self) -> Transition {
  match self.session {
    SignedIn(account, name, ..) => {
      let state = if self.opening() is Opening(_) {
        self.cancel_open()
      } else {
        self
      }
      state.ask_account(check => SignedIn(account, name, check=Some(check)))
    }
    SessionUnavailable | SignedOut => self.check_account()
    Checking(_) | SigningOut(_, _) | SignOutFailed(_, _) =>
      Transition::pure(self)
  }
}

///|
fn Workspace::account_resolved(
  self : Workspace,
  check : Int32,
  result : AccountResult,
  ids~ : IdGen,
) -> Transition {
  guard self.session is (Checking(asked) | SignedIn(_, _, check=Some(asked))) &&
    asked == check else {
    return Transition::pure(self)
  }
  match result {
    SignedOut => Transition::pure(self.signed_out())
    AccountUnavailable =>
      Transition::pure({
        ..self.cancel_open(),
        session: SessionUnavailable,
        catalog_status: Idle,
      })
    Resolved(account, name) => {
      let state = if self.current_account() == Some(account) {
        self
      } else {
        { ..self.without_list(), catalog_status: Loading, }
      }
      let transition = {
        ..state,
        session: SignedIn(account, name, check=None),
        docs: state.docs.map((id, doc) => {
          // The person decides when to try again to open it.
          if state.opening == Some(id) {
            doc
          } else {
            doc.retried()
          }
        }),
      }.advance_all(ids~)
      { ..transition, io: [Discover(account), ..transition.io], }
    }
  }
}

///|
/// Forget what only the cloud has of the account that was signed in.
fn Workspace::without_list(self : Workspace) -> Workspace {
  let state = self.cancel_open()
  state.docs
  .values()
  .filter(doc => doc.wanted is None)
  .fold(init=state, (state, doc) => state.with_doc({ ..doc, cloud: Unknown, }))
}

///|
pub fn Workspace::begin_logout(self : Self) -> Transition {
  match self.session {
    SignedIn(account, name, ..) | SignOutFailed(account, name) =>
      Transition::of(
        { ..self.cancel_open(), session: SigningOut(account, name), },
        io=[SignOut],
      )
    _ => Transition::pure(self)
  }
}

///|
fn Workspace::logout_completed(self : Workspace, ok : Bool) -> Workspace {
  match self.session {
    SigningOut(account, name) =>
      if ok {
        self.signed_out()
      } else {
        { ..self, session: SignOutFailed(account, name), }
      }
    _ => self
  }
}

///|
fn Workspace::signed_out(self : Workspace) -> Workspace {
  { ..self.without_list(), session: SignedOut, catalog_status: Idle, }
}

///|
fn Workspace::discovery_completed(
  self : Workspace,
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
      let mut state = { ..self, catalog_status: Ready, }
      for entry in entries {
        let doc = state.doc(entry.document_id())
        // The device may have the ID as a document of its own.
        guard doc.wanted is None || doc.account() == Some(account) else {
          continue
        }
        let cloud : Cloud = match entry {
          Present(_, revision, text, changed_at, ..) =>
            Listed(revision, text, changed_at)
          Deleted(_, revision) => Read(Deleted(revision))
        }
        state = state.with_doc(doc.learn(cloud))
      }
      state.advance_all(ids~)
    }
  }
}

///|
/// Read a document that only the cloud has, or try again.
pub fn Workspace::open_remote(
  self : Self,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  guard self.current_account() is Some(_) && self.opening() != Opening(id) else {
    return Transition::pure(self)
  }
  let state = self.cancel_open()
  if state.find(id) is Some(_) {
    return Transition::pure(state)
  }
  { ..state, opening: Some(id), }
  .with_doc(state.doc(id).unread())
  .advance(id, ids~)
}

///|
/// What is already on its way to the device is removed again.
pub fn Workspace::cancel_open(self : Self) -> Workspace {
  guard self.opening is Some(id) else { return self }
  { ..self, opening: None, }.with_doc(self.doc(id).unread())
}

///|
fn Workspace::read_completed(
  self : Workspace,
  id : DocumentId,
  request : Int32,
  result : RemoteResult,
  ids~ : IdGen,
) -> Transition {
  let doc = self.doc(id)
  guard doc.asking == Running(request) else { return Transition::pure(self) }
  let answered = { ..doc, asking: Idle, }
  let next = match result {
    // A server that contradicts itself has not answered.
    Found(remote) if doc.is_contradicted_by(remote) =>
      { ..doc, asking: Failed(request), }
    Found(remote) => { ..answered, cloud: Read(remote), }
    Unavailable => { ..doc, asking: Failed(request), }
    AccountChanged => answered
  }
  self
  .with_doc(next)
  .answered(
    id,
    ids~,
    account_changed=result is AccountChanged && self.account_for(doc) is Some(_),
  )
}

///|
/// The answer counts also after signing out: it tells whether the change arrived.
fn Workspace::send_completed(
  self : Workspace,
  id : DocumentId,
  request : Int32,
  result : DeliveryResult,
  ids~ : IdGen,
) -> Transition {
  let doc = self.doc(id)
  guard doc.asking == Running(request) &&
    doc.wanted is Some(record) &&
    record.pending() is Some(operation) else {
    return Transition::pure(self)
  }
  let settled = {
    ..doc,
    asking: Idle,
    wanted: Some(record.with_pending(None)),
  }
  let next = match (result, operation.change) {
    (
      Acknowledged(revision),
      Create(text, changed_at, ..)
      | Save(_, text, changed_at),
    ) => {
      let baseline = Baseline::Present(revision, text, changed_at)
      {
        ..settled.learn(Read(Present(revision, text, changed_at, path=None))),
        wanted: Some(record.with_pending(None).with_baseline(baseline)),
      }
    }
    (Acknowledged(revision), Delete(_)) =>
      settled.learn(Read(Deleted(revision)))
    // The text stays the same, but only a read tells it.
    (Acknowledged(_), Move(_, _)) => { ..settled, cloud: Unknown, }
    (RevisionConflict, _) =>
      if settled.is_behind() {
        settled
      } else {
        { ..settled, cloud: Unknown, }
      }
    (DocumentTooLarge, Create(text, _, ..) | Save(_, text, _)) =>
      { ..settled, refused_text: Some(text), }
    (OperationRejected, _) => settled
    // It may have been accepted earlier, so it stays the same operation.
    (AccountChanged, _) => { ..doc, asking: Idle, }
    (Unavailable | DocumentTooLarge, _) => { ..doc, asking: Failed(request), }
  }
  // An answer to an account that was left earlier says nothing about this one.
  let account_changed = result is AccountChanged &&
    self.account_for(doc) is Some(_)
  self.with_doc(next).answered(id, ids~, account_changed~)
}

///|
fn Workspace::answered(
  self : Workspace,
  id : DocumentId,
  account_changed~ : Bool,
  ids~ : IdGen,
) -> Transition {
  if account_changed {
    self.check_account().and_then(state => state.advance(id, ids~))
  } else {
    self.advance(id, ids~)
  }
}

///|
/// Take what the cloud has, which may be a deletion.
pub fn Workspace::accept_remote(
  self : Self,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  guard self.find(id) is Some(doc) &&
    doc.wanted is Some(record) &&
    doc.sync_phase() is Some(UpdateAvailable | DeletedInCloud(..)) else {
    return Transition::pure(self)
  }
  let accepted = match doc.cloud {
    Read(Present(revision, text, changed_at, ..)) =>
      record.with_cloud(revision, text, changed_at)
    _ => { ..record, deleting: true, }
  }
  self.with_doc({ ..doc, wanted: Some(accepted), }).retry(id, ids~)
}
