///|
let document_store : @indexed_db.Store = @indexed_db.Store::Store(
  DATABASE_NAME,
  DATABASE_VERSION,
  STORE_NAME,
)

///|
extern "js" fn random_uuid_available() -> Bool =
  #| () => typeof globalThis.crypto?.randomUUID === "function"

///|
extern "js" fn random_uuid() -> String =
  #| () => globalThis.crypto.randomUUID()

///|
#derive(Eq, Debug)
pub(all) enum OpenFailure {
  StorageUnavailable
  ReadFailed
}

///|
#derive(Eq, Debug)
pub(all) enum SaveFailure {
  InvalidSource
  StorageUnavailable
  QuotaExceeded
  WriteFailed
}

///|
#derive(Eq, Debug)
pub(all) enum CreateFailure {
  DocumentIdentityUnavailable
}

///|
#derive(Eq, Debug)
pub(all) enum DeleteFailure {
  InvalidSource
  StorageUnavailable
  QuotaExceeded
  WriteFailed
}

///|
#derive(Eq, Debug)
pub(all) enum OpenResult {
  Ready(SavedDocuments, Document?)
  OpenFailed(OpenFailure)
}

///|
#derive(Eq, Debug)
pub(all) enum SaveResult {
  Stored(Document)
  SaveFailed(SaveFailure)
}

///|
#derive(Eq, Debug)
pub(all) enum CreateResult {
  Created(DocumentId, ChangeTime)
  CreateFailed(CreateFailure)
}

///|
#derive(Eq, Debug)
pub(all) enum DeleteResult {
  Deleted(DocumentId)
  DeleteFailed(DeleteFailure)
}

///|
#derive(Eq, Debug)
pub(all) enum ReplicaFailure {
  InvalidReplica
  StorageUnavailable
  QuotaExceeded
  WriteFailed
}

///|
pub fn open(msg : @cmd.Emit[OpenResult]) -> @cmd.Cmd {
  // The upgrade must finish before the store is opened at the new version,
  // or the old records would stay as they are.
  @cmd.perform(
    upgraded => {
      if upgraded {
        scan(msg)
      } else {
        msg(OpenFailed(OpenFailure::StorageUnavailable))
      }
    },
    async fn() noraise { upgrade_storage().wait() catch { _ => false } },
  )
}

///|
fn scan(msg : @cmd.Emit[OpenResult]) -> @cmd.Cmd {
  document_store.entries(entries => {
    match entries {
      Ok(entries) => {
        let (saved, selected) = reconcile_scan(entries)
        msg(Ready(saved, selected))
      }
      Err(@indexed_db.ReadError::Unavailable) =>
        msg(OpenFailed(OpenFailure::StorageUnavailable))
      Err(Failed(_, _)) => msg(OpenFailed(OpenFailure::ReadFailed))
    }
  })
}

///|
fn replica_failure(outcome : @indexed_db.WriteError) -> ReplicaFailure {
  match outcome {
    @indexed_db.WriteError::Unavailable => ReplicaFailure::StorageUnavailable
    @indexed_db.WriteError::QuotaExceeded => ReplicaFailure::QuotaExceeded
    Failed(_, _) => ReplicaFailure::WriteFailed
  }
}

///|
fn replica_result(
  outcome : @indexed_db.WriteError?,
) -> Result[Unit, ReplicaFailure] {
  match outcome {
    None => Ok(())
    Some(failure) => Err(replica_failure(failure))
  }
}

///|
fn replica_mutations(write : ReplicaWrite) -> Array[@indexed_db.Mutation] {
  let replica = write.replica()
  let key = replica_key(replica.account(), replica.document_id())
  let replica_mutation = @indexed_db.Mutation::Set(key, encode_replica(replica))
  match write {
    Store(_) => [replica_mutation]
    Remove(_) => [@indexed_db.Mutation::Delete(key)]
    Fork(_, recovery) =>
      [
        replica_mutation,
        @indexed_db.Mutation::Set(
          source_key(recovery.id()),
          encode_document(recovery),
        ),
      ]
    PromoteSource(_) =>
      [
        replica_mutation,
        @indexed_db.Mutation::Delete(source_key(replica.document_id())),
      ]
  }
}

///|
pub fn persist_replica_write(
  saved : SavedDocuments,
  write : ReplicaWrite,
  msg : @cmd.Emit[Result[Unit, ReplicaFailure]],
) -> @cmd.Cmd {
  // Check the same transition before touching storage and again against the
  // latest snapshot on completion. Never publish the speculative snapshot.
  ignore(saved.apply_replica_write(write)) catch {
    _ => return msg(Err(ReplicaFailure::InvalidReplica))
  }
  document_store.apply(replica_mutations(write), outcome => {
    msg(replica_result(outcome))
  })
}

///|
pub fn EditingDocumentHint::remember(self : Self) -> @cmd.Cmd {
  document_store.set(EDITING_DOCUMENT_KEY, self.0.value(), _ => @cmd.none)
}

///|
fn save_result(
  document : Document,
  outcome : @indexed_db.WriteError?,
) -> SaveResult {
  match outcome {
    None => Stored(document)
    Some(@indexed_db.WriteError::Unavailable) =>
      SaveFailed(SaveFailure::StorageUnavailable)
    Some(@indexed_db.WriteError::QuotaExceeded) =>
      SaveFailed(SaveFailure::QuotaExceeded)
    Some(Failed(_, _)) => SaveFailed(SaveFailure::WriteFailed)
  }
}

///|
pub fn save(
  saved : SavedDocuments,
  document : Document,
  msg : @cmd.Emit[SaveResult],
) -> @cmd.Cmd {
  let key = source_key(document.id())
  guard saved.can_store(document.id()) else {
    return msg(SaveFailed(SaveFailure::InvalidSource))
  }
  document_store.set(key, encode_document(document), outcome => {
    msg(save_result(document, outcome))
  })
}

///|
pub fn delete(
  saved : SavedDocuments,
  document_id : DocumentId,
  msg : @cmd.Emit[DeleteResult],
) -> @cmd.Cmd {
  guard saved.find(document_id) is Some(_) else {
    return msg(DeleteFailed(DeleteFailure::InvalidSource))
  }
  let key = source_key(document_id)
  document_store.delete(key, outcome => {
    match outcome {
      None => msg(Deleted(document_id))
      Some(@indexed_db.WriteError::Unavailable) =>
        msg(DeleteFailed(DeleteFailure::StorageUnavailable))
      Some(@indexed_db.WriteError::QuotaExceeded) =>
        msg(DeleteFailed(DeleteFailure::QuotaExceeded))
      Some(Failed(_, _)) => msg(DeleteFailed(DeleteFailure::WriteFailed))
    }
  })
}

///|
pub fn create(saved : SavedDocuments) -> CreateResult {
  guard random_uuid_available() else {
    return CreateFailed(CreateFailure::DocumentIdentityUnavailable)
  }
  let id = DocumentId::parse(random_uuid()) catch {
    _ => return CreateFailed(CreateFailure::DocumentIdentityUnavailable)
  }
  guard saved.find(id) is None && !saved.blocked(source_key(id)) else {
    return CreateFailed(CreateFailure::DocumentIdentityUnavailable)
  }
  Created(id, ChangeTime::now())
}

///|
pub fn operation_id(msg : @cmd.Emit[OperationId?]) -> @cmd.Cmd {
  guard random_uuid_available() else { return msg(None) }
  let id = OperationId::parse(random_uuid()) catch { _ => return msg(None) }
  msg(Some(id))
}
