///|
pub fn Model::begin_fork(
  self : Self,
  write : @source_repository.ReplicaWrite,
) -> Model raise ActionError {
  guard write is @source_repository.ReplicaWrite::Fork(replica, recovery) else {
    raise ExpiredAction
  }
  let original = replica.document_id()
  let key = Key::replica(replica.account(), original)
  guard find_record(self.records, key) is Some(record) &&
    record.persistence is Replica(account, ReplicaAvailable, autosave) &&
    account == replica.account() else {
    raise ExpiredAction
  }
  let ownership : ForkOwnership = { account, original, recovery, }
  let transferred = {
    ..record,
    persistence: Forking(ownership, autosave),
    document: recovery.update(
      record.document.text(),
      record.document.changed_at(),
    ),
  }
  {
    ..self,
    records: add_record(remove_record(self.records, key), transferred),
  }
}

///|
/// Only a Source can cancel its window by returning to acknowledged text.
/// Replica edits must reach the persistence lane even on Undo.
fn working_document(
  saved : @source_repository.SavedDocuments,
  record : Record,
  text : String,
  changed_at : @source_repository.ChangeTime,
) -> (@source_repository.Document, Bool) {
  match record.key() {
    Replica(account, document_id) if saved
      .replica(account, document_id)
      .bind(replica => replica.live())
      is Some(live) => (live.working(text, changed_at), false)
    Source(id) if saved.find(id) is Some(original) && original.text() == text =>
      (
        original,
        record.persistence is Source(_, _) && !record.has_source_write(),
      )
    _ => (record.document.update(text, changed_at), false)
  }
}

///|
fn apply_text(
  documents : Model,
  index : Int32,
  text : String,
  changed_at : @source_repository.ChangeTime,
) -> (Model, ReadOnlyArray[Action]) {
  let record = documents.records[index]
  let (document, clean) = working_document(
    documents.saved,
    record,
    text,
    changed_at,
  )
  let lead_source = match record.lead_source {
    Unlisted if is_composing(record.edit) => Available(record.document.text())
    Unlisted => LeadSource::Available(text)
    source => source
  }
  let (documents, window) = if clean {
    (documents, None)
  } else {
    match record.pending_window() {
      Some(window) => (documents, Some({ ..window, eligibility: Deferred, }))
      None => {
        let (next, window) = allocate_autosave(documents)
        (next, Some(window))
      }
    }
  }
  let (documents, revision) = allocate_working_copy_version(documents)
  let needs_lead = match lead_source {
    Available(source) => source != text
    Unlisted => true
  }
  let pending = needs_lead ||
    window.map(window => window.eligibility == Deferred).unwrap_or(false)
  let edit : Editing = if is_composing(record.edit) {
    if pending {
      ComposingWaiting(revision)
    } else {
      ComposingIdle
    }
  } else if pending {
    Waiting(revision)
  } else {
    Idle
  }
  // The edit supersedes deletion immediately, even before IME composition ends.
  let record = match record.persistence {
    Source(origin, Writable(save, Some(_))) =>
      { ..record, persistence: Source(origin, Writable(save, None)), }
    Replica(account, ReplicaFailed(_), autosave) =>
      { ..record, persistence: Replica(account, ReplicaAvailable, autosave), }
    _ => record
  }
  let record = {
    ..record.schedule(window),
    document,
    version: revision,
    edit,
    lead_source,
  }
  let (record, effects) = match window {
    Some(window) if !is_composing(edit) => {
      let (window, effects) = autosave_effect(window, false)
      (record.schedule(Some(window)), effects)
    }
    _ => (record, [])
  }
  // Keep the most recently edited record first without rebuilding the tail.
  let records = documents.records[:].to_owned()
  if index > 0 {
    documents.records[:index].blit_to(records, dst_offset=1)
  }
  records[0] = record
  ({ ..documents, records, }, effects)
}

///|
fn mark_eligible(
  saved : @source_repository.SavedDocuments,
  record : Record,
  window : AutosaveWindow,
) -> (Record, ReadOnlyArray[Action]) {
  let record = record.schedule(Some({ ..window, eligibility: Eligible, }))
  if is_composing(record.edit) || record.has_source_write() {
    (record, [])
  } else {
    begin_save(saved, record)
  }
}

///|
fn accept_pending(
  saved : @source_repository.SavedDocuments,
  record : Record,
) -> (Record, ReadOnlyArray[Action]) {
  let record = {
    ..record,
    edit: Editing::Idle,
    lead_source: Available(record.document.text()),
  }
  match record.pending_window() {
    Some(window) => mark_eligible(saved, record, window)
    None => (record, [])
  }
}

///|
fn finish_composition(
  saved : @source_repository.SavedDocuments,
  record : Record,
) -> (Record, ReadOnlyArray[Action]) {
  // Record the end of composition without restarting work owned by deletion.
  // A failed deletion will restore the pending autosave and its subscription.
  if record.delete_status() == DeletePending {
    return (record, [])
  }
  match record.pending_window() {
    Some(window) if window.eligibility == Eligible && !record.has_source_write() =>
      begin_save(saved, record)
    Some(window) => {
      let (window, effects) = autosave_effect(window, true)
      (record.schedule(Some(window)), effects)
    }
    None => (record, [])
  }
}

///|
fn flush_visibility(
  saved : @source_repository.SavedDocuments,
  record : Record,
) -> (Record, ReadOnlyArray[Action]) {
  if record.delete_status() == DeletePending {
    return (record, [])
  }
  match record.pending_window() {
    Some(window) => mark_eligible(saved, record, window)
    None => (record, [])
  }
}

///|
priv enum AfterSave {
  Continue(DeletionFailure?)
  Delete(DeleteOperation)
}

///|
fn resume_autosave(
  saved : @source_repository.SavedDocuments,
  record : Record,
) -> (Record, ReadOnlyArray[Action]) {
  match record.pending_window() {
    Some(window) if window.eligibility == Eligible && !is_composing(record.edit) =>
      begin_save(saved, record)
    _ => (record, [])
  }
}

///|
fn complete_save(
  documents : Model,
  operation : SaveOperation,
  result : Result[@source_repository.Document, @source_repository.SaveFailure],
) -> Update raise UpdateError {
  guard locate_record(documents.records, operation.key) is Some((index, record)) &&
    record.persistence is Source(origin, lifecycle) else {
    return Superseded
  }
  let (pending, after) = match lifecycle {
    Writable(Saving(active, pending), failure) if active == operation =>
      (pending, AfterSave::Continue(failure))
    WaitingToDelete(active, deletion, pending) if active == operation =>
      (pending, AfterSave::Delete(deletion))
    _ => return Superseded
  }
  let (saved, origin, acknowledged) = match result {
    Ok(document) => {
      guard document == operation.document else {
        raise DocumentMismatch(operation.key)
      }
      guard documents.saved.apply(Stored(document)) is Some(saved) else {
        raise InvalidAcknowledgment(operation.key)
      }
      (saved, LocalDocumentOrigin::Existing, Some(document))
    }
    Err(_) =>
      (documents.saved, origin, documents.saved.find(record.document.id()))
  }
  let autosave : Autosave = if acknowledged == Some(record.document) {
    Idle
  } else {
    match (pending, result) {
      (Some(window), _) => Waiting(window)
      (None, Err(failure)) => Failed(failure)
      (None, Ok(_)) => Idle
    }
  }
  let (record, effects) = match after {
    Continue(deletion) =>
      resume_autosave(saved, {
        ..record,
        persistence: Source(
          origin,
          Writable(SourceSave::from_autosave(autosave), deletion),
        ),
      })
    Delete(_) if acknowledged is None =>
      return Applied(
        transition(
          {
            ..documents,
            records: remove_record(documents.records, operation.key),
          },
          [],
        ),
      )
    Delete(deletion) => issue_delete(record, origin, deletion, autosave)
  }
  applied_record({ ..documents, saved, }, index, record, effects)
}

///|
fn refresh_replica_record(
  documents : Model,
  previous : @source_repository.DocumentReplica?,
  replica : @source_repository.DocumentReplica,
  mounted : Key?,
) -> Model {
  let key = Key::replica(replica.account(), replica.document_id())
  guard replica.document() is Some(document) else {
    return { ..documents, records: remove_record(documents.records, key), }
  }
  guard previous is Some(previous) else { return documents }
  match locate_record(documents.records, key) {
    None if previous.document() is None => {
      let (documents, version) = allocate_working_copy_version(documents)
      {
        ..documents,
        records: add_record(documents.records, {
          ..replica_record(replica, document),
          version,
        }),
      }
    }
    Some((index, record)) => {
      guard record.persistence is Replica(account, ReplicaAvailable, autosave) &&
        account == replica.account() else {
        return documents
      }
      let restore = previous.document() is None
      let refresh = mounted != Some(key) &&
        previous.document() == Some(record.document) &&
        autosave is Idle &&
        record.edit is Idle
      if !restore && !refresh {
        // A settled revision with the record's own text brings only its
        // Change time, which the record takes without touching the editor.
        if previous.document() == Some(record.document) &&
          document.text() == record.document.text() {
          return {
            ..documents,
            records: replace_at(documents.records, index, {
              ..record,
              document,
            }),
          }
        }
        return documents
      }
      let (documents, version) = allocate_working_copy_version(documents)
      {
        ..documents,
        records: replace_at(documents.records, index, {
          ..replica_record(replica, document),
          version,
        }),
      }
    }
    None => documents
  }
}

///|
fn fail_replica_deletion(
  documents : Model,
  write : @source_repository.ReplicaWrite,
  failure : @source_repository.ReplicaFailure,
) -> Update raise UpdateError {
  let replica = write.replica()
  let key = Key::replica(replica.account(), replica.document_id())
  guard locate_record(documents.records, key) is Some((index, record)) &&
    record.persistence is Replica(account, ReplicaPending, autosave) else {
    return Superseded
  }
  guard write is @source_repository.ReplicaWrite::Remove(_) ||
    replica.is_deleting() ||
    replica.is_deleted() else {
    raise InvalidAcknowledgment(key)
  }
  let (record, effects) = resume_autosave(documents.saved, {
    ..record,
    persistence: Replica(account, ReplicaFailed(failure), autosave),
  })
  applied_record(documents, index, record, effects)
}

///|
fn advance_replica(
  documents : Model,
  write : @source_repository.ReplicaWrite,
) -> Update raise UpdateError {
  let replica = write.replica()
  // A delivery receipt can queue behind a local deletion. Once the deletion
  // commits, a failure of the receipt must not reopen the deleted document.
  if replica.document() is None &&
    documents.delete_status(
      Key::replica(replica.account(), replica.document_id()),
    )
    is Some(DeletePending) {
    return settle_replica(documents, write, None)
  }
  let saved = documents.saved.apply_replica_write(write) catch {
    _ =>
      raise InvalidAcknowledgment(
        Key::replica(replica.account(), replica.document_id()),
      )
  }
  Applied(transition({ ..documents, saved, }, []))
}

///|
fn settle_replica(
  documents : Model,
  write : @source_repository.ReplicaWrite,
  mounted : Key?,
) -> Update raise UpdateError {
  let replica = write.replica()
  let previous = documents.saved.replica(
    replica.account(),
    replica.document_id(),
  )
  // A fork completion must still own its recovery working copy before it can
  // acknowledge either side of the atomic write.
  let recovery_record = match write {
    Fork(_, recovery) => {
      guard find_record(documents.records, Key::source(recovery.id()))
        is Some(record) &&
        record.persistence is Forking(ownership, autosave) &&
        ownership.account == replica.account() &&
        ownership.original == replica.document_id() &&
        ownership.recovery == recovery else {
        return Superseded
      }
      Some((record, recovery, autosave))
    }
    _ => None
  }
  let saved = documents.saved.apply_replica_write(write) catch {
    _ =>
      raise InvalidAcknowledgment(
        Key::replica(replica.account(), replica.document_id()),
      )
  }
  match write {
    Remove(_) =>
      Applied(
        transition(
          {
            ..documents,
            saved,
            records: remove_record(
              documents.records,
              Key::replica(replica.account(), replica.document_id()),
            ),
          },
          [],
        ),
      )
    _ =>
      match recovery_record {
        None =>
          Applied(
            transition(
              refresh_replica_record(
                { ..documents, saved, },
                previous,
                replica,
                mounted,
              ),
              [],
            ),
          )
        Some((record, recovery, autosave)) => {
          // The recovery snapshot can predate an already accepted edit.
          // Transfer that edit to the Source without restarting its timer.
          let (documents, autosave) = if record.document == recovery {
            (documents, Autosave::Idle)
          } else if autosave is Idle {
            let (next, window) = allocate_autosave(documents)
            (next, Autosave::Waiting({ ..window, eligibility: Eligible, }))
          } else {
            (documents, autosave)
          }
          let recovered = {
            ..record,
            persistence: Source(
              Existing,
              Writable(SourceSave::from_autosave(autosave), None),
            ),
          }
          let (recovered, effects) = resume_autosave(saved, recovered)
          let records = add_record(
            remove_record(documents.records, record.key()),
            recovered,
          )
          let documents = { ..documents, saved, records, }
          match replica.document() {
            Some(document) => {
              let (documents, version) = allocate_working_copy_version(
                documents,
              )
              Applied(
                transition(
                  {
                    ..documents,
                    records: add_record(documents.records, {
                      ..replica_record(replica, document),
                      version,
                    }),
                  },
                  effects,
                ),
              )
            }
            None => Applied(transition(documents, effects))
          }
        }
      }
  }
}

///|
pub fn Model::start_sync(
  documents : Model,
  action : StartSync,
) -> (Model, Array[Action]) raise ActionError {
  guard locate_record(documents.records, action.key) is Some((index, current)) &&
    documents.record_sync_start(current, action.account) == Ready(action) else {
    raise ExpiredAction
  }
  (
    {
      ..documents,
      records: replace_at(documents.records, index, {
        ..current,
        persistence: StartingSync(action.account, action.document, Idle),
      }),
    },
    [
      StoreReplica(
        @source_repository.DocumentReplica(action.account, action.document).promote_source(),
      ),
    ],
  )
}

///|
fn complete_sync_start(
  documents : Model,
  write : @source_repository.ReplicaWrite,
  failure : @source_repository.ReplicaFailure?,
) -> Update raise UpdateError {
  let replica = write.replica()
  let key = Key::source(replica.document_id())
  guard find_record(documents.records, key) is Some(record) &&
    record.persistence is StartingSync(account, source, autosave) &&
    account == replica.account() else {
    return Superseded
  }
  guard write is @source_repository.ReplicaWrite::PromoteSource(_) &&
    replica.document() == Some(source) else {
    raise DocumentMismatch(key)
  }
  let (saved, persistence) = match failure {
    None => {
      let saved = documents.saved.apply_replica_write(write) catch {
        _ => raise InvalidAcknowledgment(key)
      }
      let autosave = if record.document == source {
        Autosave::Idle
      } else {
        autosave
      }
      (saved, DocumentPersistence::Replica(account, ReplicaAvailable, autosave))
    }
    Some(_) =>
      (
        documents.saved,
        DocumentPersistence::Source(
          Existing,
          Writable(SourceSave::from_autosave(autosave), None),
        ),
      )
  }
  let (record, effects) = resume_autosave(saved, { ..record, persistence, })
  Applied(
    transition(
      {
        ..documents,
        saved,
        records: add_record(remove_record(documents.records, key), record),
      },
      effects,
    ),
  )
}
