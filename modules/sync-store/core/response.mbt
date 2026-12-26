///|
/// Apply a completed I/O or timer response to `Workspace`, returning
/// follow-up driver I/O instructions and UI-facing domain events.
pub fn Workspace::apply_response(
  self : Self,
  response : Response,
  ids~ : IdGen,
) -> Transition {
  match response {
    Opened(Ok(docs)) =>
      { ..self.load_storage(docs, ids~), events: [Opened(Ok(()))], }
    Opened(Err(failure)) => Transition::of(self, events=[Opened(Err(failure))])
    DocSaved(req_id, id, ok) => self.save_completed(req_id, id, ok, ids~)
    ForkCommitted(req_id, original_id, recovery_id, ok) =>
      self.fork_committed(req_id, original_id, recovery_id, ok, ids~)
    DocDeleted(req_id, id, ok) => self.delete_completed(req_id, id, ok, ids~)
    AutosaveElapsed(id, seq) => self.autosave_elapsed(id, seq~, ids~)
    AccountResolved(result) => self.account_resolved(result, ids~)
    LogoutCompleted(confirmed) => {
      let next = self.logout_completed(confirmed)
      Transition::of(next, events=[LogoutCompleted(confirmed)])
    }
    DiscoveryCompleted(account, result) =>
      self.discovery_completed(account, result, ids~)
    RemoteFetched(account, id, result, Some(open_gen)) =>
      if open_gen == self.open_seq {
        self.opening_fetched(account, id, result)
      } else {
        Transition::pure(self)
      }
    RemoteFetched(account, id, result, None) =>
      self.document_fetched(account, id, result, ids~)
    DeliveryCompleted(account, id, op_id, result) =>
      self.delivery_completed(account, id, op_id, result, ids~)
  }
}
