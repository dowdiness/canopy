///|
/// Forget any in-flight or failed attempt to open a remote-only document.
fn Workspace::clear_remote_open(self : Self) -> Workspace {
  { ..self, remote_open: Idle, open_seq: self.open_seq + 1, }
}

///|
pub fn Workspace::open_remote(self : Self, id : DocumentId) -> Transition {
  guard self.current_account() is Some(account) else {
    return Transition::pure(self)
  }
  if self.docs.contains(id) {
    return Transition::pure(self.clear_remote_open())
  }
  if self.is_opening(id) {
    return Transition::pure(self)
  }
  let base = self.clear_remote_open()
  Transition::of({ ..base, remote_open: Fetching(id), }, io=[
    FetchRemote(account, id, Some(base.open_seq)),
  ])
}

///|
pub fn Workspace::cancel_open(self : Self) -> Workspace {
  self.clear_remote_open()
}

///|
fn Workspace::opening_fetched(
  self : Workspace,
  account : AccountId,
  id : DocumentId,
  result : RemoteResult,
) -> Transition {
  guard self.current_account() == Some(account) &&
    self.remote_open == Fetching(id) else {
    return Transition::pure(self)
  }
  match result {
    AccountChanged => { ..self, remote_open: Failed(id), }.check_account()
    Unavailable => Transition::pure({ ..self, remote_open: Failed(id), })
    Found(Present(revision, text, changed_at, ..)) => {
      let request = self.next_req_id
      let record = StoredDoc::of_account(
        id,
        account,
        text,
        changed_at,
        baseline=Present(revision, text, changed_at),
      )
      // The list has already shown that this is not the latest.
      if Doc::from_stored(record).is_behind(self.remote_catalog) {
        return { ..self, remote_open: Idle, }.open_remote(id)
      }
      Transition::of(
        {
          ..self,
          remote_open: Committing(record, request),
          next_req_id: request + 1,
        },
        io=[SaveDoc(request, record)],
      )
    }
    Found(Deleted(_) | Missing) =>
      Transition::pure({ ..self.without_remote_entry(id), remote_open: Idle, })
  }
}

///|
fn Workspace::opening_stored(
  self : Workspace,
  record : StoredDoc,
  ok : Bool,
  ids~ : IdGen,
) -> Transition {
  if !ok {
    return Transition::pure({ ..self, remote_open: Failed(record.id), })
  }
  let state = {
    ..self.with_doc(Doc::from_stored(record)),
    remote_open: Idle,
    // The list may have changed since the document was read.
  }.notice_revisions()
  { ..state.advance(record.id, ids~), events: [RemoteOpened(record.id)], }
}
