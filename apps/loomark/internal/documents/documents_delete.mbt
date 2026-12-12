///|
fn remove_record(records : Array[Record], key : Key) -> Array[Record] {
  records.filter(record => record.key() != key)
}

///|
fn issue_delete(
  record : Record,
  origin : LocalDocumentOrigin,
  operation : DeleteOperation,
  restoration : Autosave,
) -> (Record, ReadOnlyArray[Action]) {
  (
    { ..record, persistence: Source(origin, Deleting(operation, restoration)), },
    [DeleteSource(operation)],
  )
}

///|
pub fn Model::delete(self : Self, key : Key) -> Delete raise DeleteError {
  guard locate_record(self.records, key) is Some((index, record)) else {
    raise DocumentMissing(key)
  }
  let (model, plan) = self.prepare_delete(record)
  match plan {
    Pending => AlreadyPending
    Remove =>
      Accepted(
        transition({ ..model, records: remove_record(self.records, key), }, []),
      )
    Keep(updated, effects) =>
      Accepted(
        transition(
          { ..model, records: replace_at(self.records, index, updated), },
          effects,
        ),
      )
  }
}

///|
priv enum DeletePlan {
  Pending
  Remove
  Keep(Record, ReadOnlyArray[Action])
}

///|
/// Leave collection updates to the caller so a batch can build its records once.
fn Model::prepare_delete(
  self : Self,
  record : Record,
) -> (Model, DeletePlan) raise DeleteError {
  let key = record.key()
  match record.persistence {
    StartingSync(_, _, _) | Forking(_, _) =>
      raise OwnershipTransferInProgress(key)
    Source(_, WaitingToDelete(_, _, _) | Deleting(_, _))
    | Replica(_, ReplicaPending, _) => (self, Pending)
    Source(origin, Writable(save, _)) => {
      let operation : DeleteOperation = {
        key,
        document_id: record.document.id(),
        request_id: self.last_delete_request + 1,
      }
      let model = { ..self, last_delete_request: operation.request_id, }
      let restoration : Autosave = match save {
        Saving(active, pending) => {
          let record = {
            ..record,
            persistence: Source(
              origin,
              WaitingToDelete(active, operation, pending),
            ),
          }
          return (model, Keep(record, []))
        }
        Idle => Idle
        Waiting(window) => Waiting(window)
        Failed(failure) => Failed(failure)
      }
      if model.saved.find(record.document.id()) is None {
        return (model, Remove)
      }
      let (record, effects) = issue_delete(
        record, origin, operation, restoration,
      )
      (model, Keep(record, effects))
    }
    Replica(account, ReplicaAvailable | ReplicaFailed(_), autosave) => {
      guard self.saved.replica(account, record.document.id()) is Some(durable) else {
        raise ReplicaMissing(key)
      }
      let edit : ReplicaEdit = { durable, document: record.document, }
      let record = {
        ..record,
        persistence: Replica(account, ReplicaPending, autosave),
      }
      (self, Keep(record, [DeleteReplica(edit)]))
    }
  }
}

///|
fn delete_succeeded(
  model : Model,
  operation : DeleteOperation,
  document_id : @source_repository.DocumentId,
) -> Update raise UpdateError {
  guard find_record(model.records, operation.key) is Some(record) &&
    record.persistence is Source(_, Deleting(active, _)) &&
    active == operation else {
    return Superseded
  }
  guard document_id == operation.document_id else {
    raise DocumentMismatch(operation.key)
  }
  guard model.saved.apply(
      @source_repository.RepositoryChange::Deleted(document_id),
    )
    is Some(saved) else {
    raise InvalidAcknowledgment(operation.key)
  }
  Applied(
    transition(
      { ..model, saved, records: remove_record(model.records, operation.key), },
      [],
    ),
  )
}

///|
fn delete_failed(
  model : Model,
  operation : DeleteOperation,
  failure : @source_repository.DeleteFailure,
) -> Update {
  guard locate_record(model.records, operation.key) is Some((index, record)) &&
    record.persistence is Source(origin, Deleting(active, restoration)) &&
    active == operation else {
    return Superseded
  }
  let record = {
    ..record,
    persistence: Source(
      origin,
      Writable(
        SourceSave::from_autosave(restoration),
        Some({ operation, cause: failure, }),
      ),
    ),
  }
  let (record, effects) = match restoration {
    Waiting(window) if window.eligibility == Eligible &&
      !is_composing(record.edit) => begin_save(model.saved, record)
    Waiting(window) => {
      let (window, effects) = autosave_effect(window, true)
      (record.schedule(Some(window)), effects)
    }
    Idle | Failed(_) => (record, [])
  }
  applied_record(model, index, record, effects)
}
