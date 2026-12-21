///|
/// Apply a completed I/O or timer response to `Workspace`, returning
/// follow-up driver I/O instructions and UI-facing domain events.
pub fn Workspace::apply_response(
  self : Self,
  response : Response,
  ids~ : IdGen,
) -> Transition {
  match response {
    Opened(Ok(stored)) => {
      let tr = self.load_storage(stored, ids~)
      let events = tr.events.copy()
      events.insert(0, Opened(Ok(stored)))
      { workspace: tr.workspace, io: tr.io, events, }
    }
    Opened(Err(failure)) => Transition::of(self, events=[Opened(Err(failure))])
    DocSaved(req_id, id, ok) => self.save_completed(req_id, id, ok, ids~)
    ForkCommitted(req_id, original_id, recovery_id, ok) =>
      self.fork_committed(req_id, original_id, recovery_id, ok, ids~)
    DocDeleted(req_id, id, ok) => {
      let next = self.delete_completed(req_id, id, ok)
      Transition::of(next, events=[DeleteCompleted(id, ok)])
    }
    AutosaveElapsed(id, seq) => self.autosave_elapsed(id, seq~, ids~)
    AccountResolved(result) => self.account_resolved(result, ids~)
    LogoutCompleted(confirmed) => {
      let next = self.logout_completed(confirmed)
      Transition::of(next, events=[LogoutCompleted(confirmed)])
    }
    DiscoveryCompleted(account, result) =>
      self.discovery_completed(account, result)
    RemoteFetched(account, id, result, open_gen) => {
      if open_gen is Some(gen) && gen != self.open_seq {
        return Transition::pure(self)
      }
      self.remote_fetched(account, id, result, ids~)
    }
    DeliveryCompleted(account, id, op_id, result) =>
      self.delivery_completed(account, id, op_id, result, ids~)
  }
}
