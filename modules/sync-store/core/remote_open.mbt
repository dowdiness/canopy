///|
/// Clear any in-flight or failed remote-open state and remove uncommitted docs.
fn Workspace::clear_remote_open(self : Self) -> Workspace {
  let cleaned = match self.remote_open {
    Committing(cid, _) => self.without_doc(cid)
    Idle | Fetching(_) | Failed(_) => self
  }
  { ..cleaned, remote_open: Idle, open_seq: cleaned.open_seq + 1, }
}

///|
pub fn Workspace::open_remote(self : Self, id : DocumentId) -> Transition {
  guard self.current_account() is Some(acc) else {
    return Transition::pure(self)
  }
  if self.docs.contains(id) && !self.is_committing(id) {
    return Transition::pure(self.clear_remote_open())
  }
  if self.is_opening(id) {
    return Transition::pure(self)
  }
  let base = self.clear_remote_open()
  let open_gen = Some(base.open_seq)
  Transition::of({ ..base, remote_open: Fetching(id), }, io=[
    FetchRemote(acc, id, open_gen),
  ])
}

///|
pub fn Workspace::cancel_open(self : Self) -> Workspace {
  self.clear_remote_open()
}

///|
pub fn Workspace::remote_fetched(
  self : Self,
  account : AccountId,
  id : DocumentId,
  result : RemoteResult,
  ids~ : IdGen,
) -> Transition {
  guard self.current_account() == Some(account) else {
    return Transition::pure(self)
  }
  match result {
    AccountChanged =>
      Transition::of({ ..self, session: Checking, }, io=[ResolveAccount])
    Unavailable =>
      if self.remote_open == Fetching(id) {
        Transition::pure({ ..self, remote_open: Failed(id), })
      } else {
        Transition::pure(self)
      }
    Found(remote) => {
      let was_opening = self.remote_open == Fetching(id)
      let state = if was_opening {
        { ..self, remote_open: Idle, }
      } else {
        self
      }
      match state.docs.get(id) {
        None =>
          match remote {
            Present(rev, text, changed_at) => {
              guard was_opening else { return Transition::pure(state) }
              let doc : Doc = {
                id,
                text,
                saved_text: None,
                changed_at,
                replica: Some({
                  account,
                  baseline: Present(rev, text, changed_at),
                  phase: Ready,
                }),
                save: Dirty,
                lifecycle: Live,
                edit_seq: 0,
              }
              let req_id = state.next_req_id
              let tr = state.persist_raw(doc)
              {
                ..tr,
                workspace: {
                  ..tr.workspace,
                  remote_open: Committing(id, req_id),
                },
              }
            }
            Deleted(_) | Missing =>
              Transition::pure(state.without_remote_entry(id))
          }
        Some(doc) => {
          guard doc.replica is Some(rep) else { return Transition::pure(state) }
          let local_clean = rep.baseline.text() == Some(doc.text)
          match remote {
            Present(rev, rtext, rtime) =>
              if rtext == doc.text {
                state.persist_raw({
                  ..doc,
                  replica: Some({
                    ..rep,
                    baseline: Present(rev, rtext, rtime),
                    phase: Ready,
                  }),
                })
              } else if local_clean {
                state.persist_raw({
                  ..doc,
                  replica: Some({ ..rep, phase: UpdateAvailable(remote), }),
                })
              } else {
                let recovery_id = (ids.document_id)()
                let recovery_doc : Doc = {
                  id: recovery_id,
                  text: doc.text,
                  saved_text: None,
                  changed_at: doc.changed_at,
                  replica: None,
                  save: Dirty,
                  lifecycle: Live,
                  edit_seq: 0,
                }
                let remote_doc : Doc = {
                  ..doc,
                  text: rtext,
                  saved_text: None,
                  changed_at: rtime,
                  lifecycle: Live,
                  replica: Some({
                    ..rep,
                    baseline: Present(rev, rtext, rtime),
                    phase: Ready,
                  }),
                  save: Dirty,
                }
                let tr1 = state.persist_raw(recovery_doc)
                let tr2 = tr1.workspace.persist_raw(remote_doc)
                let io : Array[IoEffect] = []
                io.append(tr1.io)
                io.append(tr2.io)
                let events : Array[Event] = []
                events.append(tr1.events)
                events.append(tr2.events)
                events.push(Forked(id, recovery_id))
                { workspace: tr2.workspace, io, events, }
              }
            Deleted(_) =>
              if local_clean {
                state.persist_raw({
                  ..doc,
                  replica: Some({ ..rep, phase: UpdateAvailable(remote), }),
                })
              } else {
                state.persist_raw({
                  ..doc,
                  replica: Some({ ..rep, phase: Diverged(remote), }),
                })
              }
            Missing =>
              state.persist_doc(
                {
                  ..doc,
                  replica: Some({ ..rep, baseline: Missing, phase: Ready, }),
                },
                ids~,
              )
          }
        }
      }
    }
  }
}
