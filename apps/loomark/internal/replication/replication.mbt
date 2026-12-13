///|
/// Work whose state has already been recorded by Replication.
#derive(Eq, Debug)
pub(all) enum Effect {
  Persist(@replica_persistence.Attempt)
  Network(@sync.Action)
}

///|
/// A classified delivery response; transport decoding is owned by the HTTP
/// adapter, while the transition and causal ordering belong here.
#derive(Eq, Debug)
pub(all) enum DeliveryResult {
  Acknowledged(@source_repository.SavedRevision)
  RevisionConflict
  AccountChanged
  DocumentTooLarge
  OperationRejected
  Unavailable
}

///|
#derive(Eq, Debug)
pub(all) suberror ExpiredRetry {
  ExpiredRetry
}

///|
/// The canonical durable Replica produced by one consumed selection.
#derive(Eq, Debug)
pub struct SelectedReplica {
  priv replica : @source_repository.DocumentReplica
}

///|
pub fn SelectedReplica::replica(
  self : Self,
) -> @source_repository.DocumentReplica {
  self.replica
}

///|
/// Owns the ordering between durable Replica writes and remote work.
#derive(Eq, Debug)
pub struct State {
  priv protocol : @sync.State
  priv persistence : @replica_persistence.State
}

///|
pub fn State::State(
  protocol~ : @sync.State = @sync.State(),
  persistence~ : @replica_persistence.State = @replica_persistence.State(),
) -> State {
  { protocol, persistence, }
}

///|
pub fn State::protocol(self : Self) -> @sync.State {
  self.protocol
}

///|
pub fn State::persistence(self : Self) -> @replica_persistence.State {
  self.persistence
}

///|
pub fn State::with_protocol(self : Self, protocol : @sync.State) -> Self {
  { ..self, protocol, }
}

///|
/// Only live stores can be replaced. Transfers and removals own their writes.
fn State::editing_base(
  self : Self,
  durable : @source_repository.DocumentReplica,
) -> @source_repository.DocumentReplica? {
  match self.persistence.pending_write(durable.identity()) {
    None => Some(durable)
    Some(Store(candidate)) if candidate.document() is Some(_) =>
      Some(candidate.editing_base(durable))
    Some(_) => None
  }
}

///|
pub fn State::delete_local(
  self : Self,
  durable : @source_repository.DocumentReplica,
  working : @source_repository.Document,
) -> (Self, Effect?) {
  guard self.editing_base(durable) is Some(base) else {
    abort("deletion requires an editable replica")
  }
  let (protocol, deletion) = self.protocol.delete(base, working, durable~)
  let (persistence, attempt) = self.persistence.submit_deletion(deletion)
  ({ protocol, persistence, }, attempt.map(value => Effect::Persist(value)))
}

///|
/// Admit eligible local text before any retry can replay an obsolete candidate.
/// Keep receipt and baseline facts when updating a failed live Store. A failed
/// atomic transfer must still be retried by its owner.
pub fn State::save_local(
  self : Self,
  durable : @source_repository.DocumentReplica,
  working : @source_repository.Document,
) -> (Self, Effect?) {
  guard self.editing_base(durable) is Some(base) else { return (self, None) }
  let (protocol, write) = self.protocol.save(base, working)
  let self = { ..self, protocol, }
  match write {
    Some(write) => self.submit(write)
    None =>
      match self.status(durable.account(), durable.document_id()) {
        Retryable(_, _) => self.submit(base.store())
        // Undo can release interrupted sync without changing durable text.
        // Leave explicit retries and blocked deliveries alone.
        Current if self.activity(durable) is Idle =>
          self.settle_replica(durable)
        _ => (self, None)
      }
  }
}

///|
/// The newest Replica fact available to projections, including failed writes.
pub fn State::head(
  self : Self,
  durable : @source_repository.DocumentReplica,
) -> @source_repository.DocumentReplica {
  self.persistence
  .pending(durable.account(), durable.document_id())
  .unwrap_or(durable)
}

///|
pub fn State::pending(
  self : Self,
  account : @source_repository.AccountId,
  document_id : @source_repository.DocumentId,
) -> @source_repository.DocumentReplica? {
  self.persistence.pending(account, document_id)
}

///|
pub fn State::status(
  self : Self,
  account : @source_repository.AccountId,
  document_id : @source_repository.DocumentId,
) -> @replica_persistence.Status {
  self.persistence.status(account, document_id)
}

///|
pub fn State::submit(
  self : Self,
  write : @source_repository.ReplicaWrite,
) -> (Self, Effect?) {
  let (persistence, attempt) = self.persistence.submit(write)
  ({ ..self, persistence, }, attempt.map(value => Effect::Persist(value)))
}

///|
pub fn State::retry_save(
  self : Self,
  retry : @replica_persistence.Retry,
) -> (Self, Effect) raise ExpiredRetry {
  let (persistence, attempt) = self.persistence.retry(retry) catch {
    _ => raise ExpiredRetry
  }
  ({ ..self, persistence, }, Persist(attempt))
}

///|
pub fn State::retry_sync(
  self : Self,
  saved : @source_repository.SavedDocuments,
  retry : @sync.Retry,
) -> (Self, Effect) raise ExpiredRetry {
  guard self.persistence.status(retry.account(), retry.document_id())
    is @replica_persistence.Status::Current &&
    saved.replica(retry.account(), retry.document_id()) is Some(durable) else {
    raise ExpiredRetry
  }
  let (protocol, action) = self.protocol.retry(durable, retry) catch {
    _ => raise ExpiredRetry
  }
  ({ ..self, protocol, }, Effect::Network(action))
}

///|
pub fn State::retry_selection(
  self : Self,
  saved : @source_repository.SavedDocuments,
  retry : @sync.SelectionRetry,
) -> (Self, Effect) raise ExpiredRetry {
  match retry {
    Refresh(_, action) => {
      // The network task can outlive the selection that offered this button.
      guard self.protocol.selection_activity() is Retryable(current) &&
        current == retry else {
        raise ExpiredRetry
      }
      self.retry_sync(saved, action)
    }
    Initial(failed) => {
      guard saved.replica(failed.account(), failed.document_id()) is None &&
        self.persistence.pending(failed.account(), failed.document_id()) is None else {
        raise ExpiredRetry
      }
      let (protocol, action) = self.protocol.retry_open(failed) catch {
        _ => raise ExpiredRetry
      }
      ({ ..self, protocol, }, Effect::Network(action))
    }
  }
}

///|
pub fn State::activity(
  self : Self,
  durable : @source_repository.DocumentReplica,
) -> @sync.Activity {
  self.protocol.activity(durable)
}

///|
pub fn State::retry_document(
  self : Self,
  account : @source_repository.AccountId,
  document_id : @source_repository.DocumentId,
) -> (Self, Effect?) {
  match self.persistence.advance((account, document_id), retry_failed=true) {
    Retrying(persistence, attempt) =>
      ({ ..self, persistence, }, Some(Persist(attempt)))
    Current | Wait => (self, None)
  }
}

///|
pub fn State::complete(
  self : Self,
  attempt : @replica_persistence.Attempt,
  result : Result[Unit, @source_repository.ReplicaFailure],
) -> (Self, @replica_persistence.Completion) raise @replica_persistence.StaleAttempt {
  let (persistence, completion) = self.persistence.complete(attempt, result)
  let protocol = match completion {
    Current(Remove(replica) | Fork(replica, _)) =>
      self.protocol.forget_replica(replica.identity())
    Current(Store(replica)) if replica.is_deleted() =>
      self.protocol.forget_replica(replica.identity())
    _ => self.protocol
  }
  ({ protocol, persistence, }, completion)
}

///|
/// Consume one delivery outcome against the causal Replica head. No remote
/// work may bypass pending durability; uncertain delivery retains its ID until
/// a later retry, while a conflict may read immediately only on a current lane.
pub fn State::finish_delivery(
  self : Self,
  saved : @source_repository.SavedDocuments,
  attempt : @sync.DeliveryAttempt,
  result : DeliveryResult,
) -> (Self, Effect?) raise @sync.WorkError {
  guard saved.replica(attempt.account(), attempt.document_id()) is Some(durable) else {
    raise @sync.WorkError::StaleWork
  }
  let base = self.head(durable)
  let (protocol, receipt) = match result {
    Acknowledged(revision) =>
      self.protocol.acknowledged(base, attempt, revision)
    RevisionConflict => {
      let protocol = self.protocol.revision_conflict(base, attempt)
      return { ..self, protocol, }.settle_replica(durable)
    }
    // A DELETE carries no document text. Retiring its ID on an unexpected
    // size error would immediately schedule the same deletion again.
    DocumentTooLarge if base.directive() is Send(operation) &&
      operation.content() is Delete => {
      let protocol = self.protocol.delivery_failed(base, attempt)
      return ({ ..self, protocol, }, None)
    }
    DocumentTooLarge | OperationRejected =>
      self.protocol.operation_rejected(
        base,
        attempt,
        too_large=result is DocumentTooLarge,
      )
    AccountChanged | Unavailable => {
      let protocol = self.protocol.delivery_failed(base, attempt)
      return ({ ..self, protocol, }, None)
    }
  }
  let (persistence, attempt) = self.persistence.submit_receipt(base, receipt) catch {
    _ => raise @sync.WorkError::StaleWork
  }
  ({ protocol, persistence, }, attempt.map(value => Effect::Persist(value)))
}

///|
/// Reconcile an accepted remote read against the newest causal Replica head.
/// A resulting write must commit before advancement; without a write, only the
/// current account and persistence lane may advance. Work errors stay with the caller.
pub fn State::receive_remote(
  self : Self,
  durable : @source_repository.DocumentReplica,
  attempt : @sync.ReadAttempt,
  remote : @source_repository.RemoteDocument,
) -> (Self, Effect?) raise @sync.WorkError {
  let base = self.head(durable)
  let (protocol, write) = self.protocol.received(base, attempt, remote)
  let self = { ..self, protocol, }
  match write {
    Some(write) => self.submit(write)
    None if protocol.activity(base) is Retryable(_) => (self, None)
    None => self.settle_replica(durable)
  }
}

///|
fn State::advance(
  self : Self,
  key : (@source_repository.AccountId, @source_repository.DocumentId),
  replica : @source_repository.DocumentReplica?,
  retry_failed~ : Bool,
) -> (Self, Effect?) {
  match self.persistence.advance(key, retry_failed~) {
    Current => ()
    Wait => return (self, None)
    Retrying(persistence, attempt) =>
      return ({ ..self, persistence, }, Some(Persist(attempt)))
  }
  let (protocol, step) = self.protocol.advance_selection(replica)
  let self = { ..self, protocol, }
  match step {
    Wait if replica is Some(replica) => {
      let (protocol, action) = protocol.advance(replica)
      ({ ..self, protocol, }, action.map(value => Effect::Network(value)))
    }
    @sync.SelectionStep::Wait => (self, None)
    Fetch(attempt) =>
      (self, Some(Effect::Network(@sync.Action::OpenRemote(attempt))))
    Persist(write) => self.submit(write)
  }
}

///|
/// Record a remote selection. Existing Replicas use their ordinary sync lane;
/// only a remote-only document requires a selection-specific fetch.
pub fn State::select(
  self : Self,
  saved : @source_repository.SavedDocuments,
  document_id : @source_repository.DocumentId,
) -> (Self, Effect?) {
  guard self.protocol.remote_entry(document_id)
    is Some(@source_repository.RemoteEntry::Present(_, _, _, _)) &&
    self.protocol.session() is @sync.Session::Current(account, _) else {
    return (self, None)
  }
  let protocol = self.protocol.select(document_id)
  { ..self, protocol, }.advance(
    (account, document_id),
    saved.replica(account, document_id),
    retry_failed=true,
  )
}

///|
/// Accept a selected remote response only while the document remains
/// remote-only, then make the received Replica durable before activation.
pub fn State::opened(
  self : Self,
  saved : @source_repository.SavedDocuments,
  attempt : @sync.OpenAttempt,
  remote : @source_repository.RemoteDocument,
) -> (Self, Effect?) raise @sync.WorkError {
  let account = attempt.account()
  let document_id = attempt.document_id()
  guard saved.replica(account, document_id) is None &&
    self.persistence.pending(account, document_id) is None else {
    raise @sync.WorkError::StaleWork
  }
  let (protocol, write) = self.protocol.opened(attempt, remote)
  let self = { ..self, protocol, }
  match write {
    Some(write) => self.submit(write)
    None => (self, None)
  }
}

///|
/// Consume a selection only when its canonical Replica is durable and still
/// satisfies the current catalog requirement.
pub fn State::take_selection(
  self : Self,
  saved : @source_repository.SavedDocuments,
) -> (Self, SelectedReplica?, Effect?) {
  guard self.protocol.ready_selection()
    is Some({ intent, account, document_id, }) &&
    self.protocol.session() is @sync.Session::Current(current, _) &&
    current == account &&
    self.persistence.status(account, document_id)
    is @replica_persistence.Status::Current &&
    saved.replica(account, document_id) is Some(replica) &&
    self.protocol.remote_entry(document_id)
    is Some(@source_repository.RemoteEntry::Present(_, required, _, _)) &&
    replica.open(required) is @source_repository.OpenStep::Ready else {
    return (self, None, None)
  }
  let protocol = self.protocol.complete_selection(intent) catch {
    _ => abort("ready open must complete")
  }
  let (self, effect) = { ..self, protocol, }.settle_replica(replica)
  (self, Some({ replica, }), effect)
}

///|
pub fn State::cancel_selection(self : Self) -> Self {
  { ..self, protocol: self.protocol.cancel_selection(), }
}

///|
/// Start at most one next remote action for a Replica whose durable write lane
/// is current. The protocol marks the action active before exposing the effect.
pub fn State::settle_replica(
  self : Self,
  replica : @source_repository.DocumentReplica,
) -> (Self, Effect?) {
  guard self.protocol.session() is @sync.Session::Current(current, _) &&
    current == replica.account() else {
    return (self, None)
  }
  self.advance(replica.identity(), Some(replica), retry_failed=false)
}

///|
/// Account recovery retries failed writes. Discovery only advances current lanes.
pub fn State::settle_account(
  self : Self,
  saved : @source_repository.SavedDocuments,
  account : @source_repository.AccountId,
  retry_failed~ : Bool,
) -> (Self, Array[Effect]) {
  guard self.protocol.session() is @sync.Session::Current(current, _) &&
    current == account else {
    return (self, [])
  }
  let mut state = self
  let effects = []
  saved
  .replicas_for(account)
  .each((_, replica) => {
    let (next, effect) = state.advance(
      replica.identity(),
      Some(replica),
      retry_failed~,
    )
    state = next
    if effect is Some(effect) {
      effects.push(effect)
    }
  })
  (state, effects)
}

///|
pub extend Effect with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend Effect with Eq::{equal, not_equal}

///|
pub extend DeliveryResult with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend DeliveryResult with Eq::{equal, not_equal}

///|
pub extend ExpiredRetry with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend ExpiredRetry with Eq::{equal, not_equal}

///|
pub extend SelectedReplica with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend SelectedReplica with Eq::{equal, not_equal}

///|
pub extend State with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend State with Eq::{equal, not_equal}
