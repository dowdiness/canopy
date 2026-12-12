///|
#derive(Eq, Debug)
pub struct Attempt {
  priv id : Int32
  priv write : @source_repository.ReplicaWrite
}

///|
pub fn Attempt::write(self : Self) -> @source_repository.ReplicaWrite {
  self.write
}

///|
#derive(Eq, Debug)
pub struct Retry {
  priv account : @source_repository.AccountId
  priv document_id : @source_repository.DocumentId
  priv failed_attempt : Int32
}

///|
#derive(Eq, Debug)
pub(all) enum Status {
  Current
  Persisting
  Retryable(Retry, @source_repository.ReplicaFailure)
}

///|
#derive(Eq, Debug)
pub(all) enum Completion {
  Current(@source_repository.ReplicaWrite)
  Superseded(@source_repository.ReplicaWrite, Attempt)
  Retryable(
    @source_repository.ReplicaWrite,
    Retry,
    @source_repository.ReplicaFailure,
  )
  Failed(@source_repository.ReplicaWrite, @source_repository.ReplicaFailure)
}

///|
#derive(Eq, Debug)
pub(all) suberror StaleAttempt {
  StaleAttempt
}

///|
#derive(Eq, Debug)
pub(all) suberror ExpiredRetry {
  ExpiredRetry
}

///|
#derive(Eq, Debug)
priv enum LaneState {
  Persisting(Attempt, @source_repository.ReplicaWrite?)
  DeleteQueued(Attempt, @source_repository.LocalDeletion)
  Deleting(
    Attempt,
    @source_repository.LocalDeletion,
    @source_repository.ReplicaWrite?,
  )
  Failed(
    Int32,
    @source_repository.ReplicaWrite,
    @source_repository.ReplicaFailure,
  )
}

///|
type LaneKey = (@source_repository.AccountId, @source_repository.DocumentId)

///|
#derive(Eq, Debug)
pub struct State {
  priv lanes : @sorted_map.SortedMap[LaneKey, LaneState]
  priv last_attempt_id : Int32
}

///|
pub fn State::State() -> State {
  { lanes: @sorted_map.SortedMap::empty(), last_attempt_id: 0, }
}

///|
fn State::attempt(
  self : Self,
  write : @source_repository.ReplicaWrite,
) -> (Self, Attempt) {
  let id = self.last_attempt_id + 1
  ({ ..self, last_attempt_id: id, }, { id, write, })
}

///|
fn State::replace(self : Self, key : LaneKey, state : LaneState) -> Self {
  { ..self, lanes: self.lanes.insert(key, state), }
}

///|
fn State::start_write(
  self : Self,
  key : LaneKey,
  write : @source_repository.ReplicaWrite,
) -> (Self, Attempt) {
  let (self, attempt) = self.attempt(write)
  (self.replace(key, Persisting(attempt, None)), attempt)
}

///|
fn State::start_deletion(
  self : Self,
  key : LaneKey,
  deletion : @source_repository.LocalDeletion,
) -> (Self, Attempt) {
  let (self, attempt) = self.attempt(deletion.write)
  (self.replace(key, Deleting(attempt, deletion, None)), attempt)
}

///|
fn State::remove(self : Self, key : LaneKey) -> Self {
  { ..self, lanes: self.lanes.remove(key), }
}

///|
fn LaneState::latest(self : Self) -> @source_repository.ReplicaWrite {
  match self {
    Persisting(_, Some(write))
    | Deleting(_, _, Some(write))
    | Failed(_, write, _) => write
    Persisting(active, None) | Deleting(active, _, None) => active.write
    DeleteQueued(_, deletion) => deletion.write
  }
}

///|
pub fn State::pending_write(
  self : Self,
  key : LaneKey,
) -> @source_repository.ReplicaWrite? {
  self.lanes.get(key).map(LaneState::latest)
}

///|
pub fn State::pending(
  self : Self,
  account : @source_repository.AccountId,
  document_id : @source_repository.DocumentId,
) -> @source_repository.DocumentReplica? {
  self.pending_write((account, document_id)).map(write => write.replica())
}

///|
/// Every write that may still commit, including an older in-flight write
/// before its queued replacement. Neither candidate is durable yet.
pub fn State::pending_writes(
  self : Self,
) -> Iter[@source_repository.ReplicaWrite] {
  self.lanes
  .values()
  .flat_map(lane => {
    match lane {
      Persisting(active, waiting) | Deleting(active, _, waiting) =>
        Some(active.write).iter().concat(waiting.iter())
      DeleteQueued(active, deletion) =>
        Some(active.write).iter().concat(Some(deletion.write).iter())
      Failed(_, write, _) => Some(write).iter()
    }
  })
}

///|
pub fn State::status(
  self : Self,
  account : @source_repository.AccountId,
  document_id : @source_repository.DocumentId,
) -> Status {
  match self.lanes.get((account, document_id)) {
    None => Current
    Some(Persisting(_, _) | Deleting(_, _, _) | DeleteQueued(_, _)) =>
      Status::Persisting
    Some(Failed(failed_attempt, _, failure)) =>
      Retryable({ account, document_id, failed_attempt, }, failure)
  }
}

///|
pub fn State::submit(
  self : Self,
  write : @source_repository.ReplicaWrite,
) -> (Self, Attempt?) {
  let key = write.replica().identity()
  let write = match self.lanes.get(key) {
    Some(Persisting(active, waiting)) => {
      let next = waiting.map_or(write, current => current.coalesce(write))
      return (self.replace(key, Persisting(active, Some(next))), None)
    }
    // A late ordinary store cannot supersede a confirmed deletion.
    Some(DeleteQueued(_, _) | Deleting(_, _, _)) => return (self, None)
    Some(Failed(_, retained, _)) => retained.coalesce(write)
    None => write
  }
  let (self, attempt) = self.start_write(key, write)
  (self, Some(attempt))
}

///|
/// A queued deletion can still absorb a receipt. Once its write has started,
/// the resolved write must follow it in a separate transaction.
pub fn State::submit_receipt(
  self : Self,
  base : @source_repository.DocumentReplica,
  receipt : @source_repository.DeliveryReceipt,
) -> (Self, Attempt?) raise @source_repository.ReceiptMismatch {
  let key = base.identity()
  let lane = match self.lanes.get(key) {
    Some(DeleteQueued(active, deletion)) =>
      DeleteQueued(active, deletion.with_receipt(receipt))
    Some(Deleting(active, deletion, _)) => {
      let resolved = deletion.with_receipt(receipt)
      Deleting(active, resolved, Some(resolved.write))
    }
    _ => return self.submit(receipt.apply(base))
  }
  (self.replace(key, lane), None)
}

///|
/// Documents owns failures until the first write carrying its deletion commits.
/// A receipt queued behind that commit belongs to persistence again.
pub fn State::submit_deletion(
  self : Self,
  deletion : @source_repository.LocalDeletion,
) -> (Self, Attempt?) {
  let key = deletion.write.replica().identity()
  match self.lanes.get(key) {
    Some(Persisting(active, _)) =>
      (self.replace(key, DeleteQueued(active, deletion)), None)
    Some(Deleting(_, _, _) | DeleteQueued(_, _)) =>
      abort("deletion already pending")
    Some(Failed(_, _, _)) | None => {
      let (self, attempt) = self.start_deletion(key, deletion)
      (self, Some(attempt))
    }
  }
}

///|
pub(all) enum LaneStep {
  Current
  Wait
  Retrying(State, Attempt)
}

///|
/// Decide whether remote work can proceed from the same lookup that admits
/// a local retry. Only a previously rendered control needs a Retry token.
pub fn State::advance(
  self : Self,
  key : LaneKey,
  retry_failed~ : Bool,
) -> LaneStep {
  match self.lanes.get(key) {
    None => Current
    Some(Failed(_, retained, _)) if retry_failed => {
      let (state, attempt) = self.start_write(key, retained)
      Retrying(state, attempt)
    }
    Some(_) => Wait
  }
}

///|
pub fn State::retry(
  self : Self,
  retry : Retry,
) -> (Self, Attempt) raise ExpiredRetry {
  let key = (retry.account, retry.document_id)
  guard self.lanes.get(key) is Some(Failed(failed_attempt, retained, _)) &&
    failed_attempt == retry.failed_attempt else {
    raise ExpiredRetry
  }
  self.start_write(key, retained)
}

///|
pub fn State::complete(
  self : Self,
  attempt : Attempt,
  result : Result[Unit, @source_repository.ReplicaFailure],
) -> (Self, Completion) raise StaleAttempt {
  let replica = attempt.write.replica()
  let key = replica.identity()
  guard self.lanes.get(key) is Some(lane) else { raise StaleAttempt }
  let active = match lane {
    Persisting(active, _) | DeleteQueued(active, _) | Deleting(active, _, _) =>
      active
    Failed(_, _, _) => raise StaleAttempt
  }
  guard active == attempt else { raise StaleAttempt }
  match (result, lane) {
    (Ok(_), DeleteQueued(_, deletion)) => {
      let (self, next) = self.start_deletion(
        key,
        deletion.after_commit(replica),
      )
      (self, Superseded(active.write, next))
    }
    (Ok(_), Persisting(_, waiting) | Deleting(_, _, waiting)) => {
      guard waiting is Some(write) else {
        return (self.remove(key), Current(active.write))
      }
      let (self, next) = self.start_write(key, write)
      (self, Superseded(active.write, next))
    }
    (Err(failure), DeleteQueued(_, deletion) | Deleting(_, deletion, _)) => {
      let state = match deletion.restore() {
        Some(live) =>
          self.replace(key, Failed(active.id, live.store(), failure))
        None => self.remove(key)
      }
      (state, Failed(deletion.write, failure))
    }
    (Err(failure), Persisting(_, waiting)) => {
      if active.write is @source_repository.ReplicaWrite::PromoteSource(_) {
        return (self.remove(key), Failed(active.write, failure))
      }
      let retained = waiting.map_or(active.write, write => {
        active.write.coalesce(write)
      })
      (
        self.replace(key, Failed(active.id, retained, failure)),
        Retryable(
          retained,
          {
            account: replica.account(),
            document_id: replica.document_id(),
            failed_attempt: active.id,
          },
          failure,
        ),
      )
    }
    (_, Failed(_, _, _)) => raise StaleAttempt
  }
}

///|
pub extend Attempt with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend Attempt with Eq::{equal, not_equal}

///|
pub extend Completion with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend Completion with Eq::{equal, not_equal}

///|
pub extend ExpiredRetry with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend ExpiredRetry with Eq::{equal, not_equal}

///|
pub extend Retry with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend Retry with Eq::{equal, not_equal}

///|
pub extend StaleAttempt with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend StaleAttempt with Eq::{equal, not_equal}

///|
pub extend State with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend State with Eq::{equal, not_equal}

///|
pub extend Status with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend Status with Eq::{equal, not_equal}
