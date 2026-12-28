///|
/// Record what a finished I/O or timer tells, and continue with it.
pub fn Workspace::apply_response(
  self : Self,
  response : Response,
  ids~ : IdGen,
) -> Transition {
  let transition = match response {
    Opened(Ok(records)) => {
      let transition = self
        .load(records, ids~)
        .and_then(state => state.check_account())
      { ..transition, events: [Opened(Ok(())), ..transition.events], }
    }
    Opened(Err(failure)) => Transition::of(self, events=[Opened(Err(failure))])
    Written(id, ok) => self.written(id, ok, ids~)
    AutosaveElapsed(id, timer) => self.autosave_elapsed(id, timer, ids~)
    AccountResolved(check, result) => self.account_resolved(check, result, ids~)
    LogoutCompleted(ok) =>
      Transition::of(self.logout_completed(ok), events=[LogoutCompleted(ok)])
    DiscoveryCompleted(request, result) =>
      self.discovery_completed(request, result, ids~)
    ReadCompleted(id, request, result) =>
      self.read_completed(id, request, result, ids~)
    SendCompleted(id, request, result) =>
      self.send_completed(id, request, result, ids~)
  }
  transition.telling_deletions(self)
}
