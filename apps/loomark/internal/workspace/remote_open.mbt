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
                account: Some(account),
                sync: Synced(rev, text),
                save: Dirty,
                deleting: false,
                ephemeral: false,
                edit_seq: 0,
              }
              let req_id = state.next_req_id
              let (persisted, eff) = state.persist_doc(doc)
              ({ ..persisted, remote_open: Committing(id, req_id), }, eff)
            }
            Deleted(_) | Missing => {
              let catalog = state.remote_catalog.copy()
              catalog.remove(id)
              ({ ..state, remote_catalog: catalog, }, [])
            }
          }
        Some(doc) => {
          let base_rev = sync_base_revision(doc.sync)
          let synced_text = synced_text_of(doc.sync)
          let local_clean = synced_text.map_or(false, t => t == doc.text)
          let next_sync : SyncState = match remote {
            Present(rev, rtext, _) if rtext == doc.text => Synced(rev, rtext)
            Present(_, _, _) | Deleted(_) if local_clean =>
              UpdateAvailable(base_rev, remote)
            Present(_, _, _) | Deleted(_) => Diverged(base_rev, remote)
            Missing => Local
          }
          let next_doc = { ..doc, sync: next_sync, }
          state.persist_doc(next_doc)
        }
      }
    }
  }
}
