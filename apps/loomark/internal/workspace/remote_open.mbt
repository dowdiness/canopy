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
pub fn Workspace::open_remote(
  self : Self,
  id : DocumentId,
) -> (Workspace, Array[Effect]) {
  guard self.current_account() is Some(acc) else { return (self, []) }
  if self.docs.contains(id) && !self.is_committing(id) {
    return (self.clear_remote_open(), [])
  }
  if self.is_opening(id) {
    return (self, [])
  }
  let base = self.clear_remote_open()
  ({ ..base, remote_open: Fetching(id), }, [FetchRemote(acc, id)])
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
) -> (Workspace, Array[Effect]) {
  guard self.current_account() == Some(account) else { return (self, []) }
  match result {
    AccountChanged => ({ ..self, session: Checking, }, [ResolveAccount])
    Unavailable =>
      if self.remote_open == Fetching(id) {
        ({ ..self, remote_open: Failed(id), }, [])
      } else {
        (self, [])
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
              guard was_opening else { return (state, []) }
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
              let (persisted, eff) = state.persist_raw(doc)
              ({ ..persisted, remote_open: Committing(id, req_id), }, eff)
            }
            Deleted(_) | Missing => {
              let catalog = state.remote_catalog.copy()
              catalog.remove(id)
              ({ ..state, remote_catalog: catalog, }, [])
            }
          }
        Some(doc) => {
          guard doc.replica is Some(rep) else { return (state, []) }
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
                let recovery_id = DocumentId::generate()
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
                let (s1, eff1) = state.persist_raw(recovery_doc)
                let (s2, eff2) = s1.persist_raw(remote_doc)
                let effs : Array[Effect] = []
                effs.append(eff1)
                effs.append(eff2)
                effs.push(Forked(id, recovery_id))
                (s2, effs)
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
              state.persist_doc({
                ..doc,
                replica: Some({ ..rep, baseline: Missing, phase: Ready, }),
              })
          }
        }
      }
    }
  }
}
