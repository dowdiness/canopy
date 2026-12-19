///|
let document_store : @indexed_db.Store = @indexed_db.Store::Store(
  DATABASE_NAME,
  DATABASE_VERSION,
  STORE_NAME,
)

///|
extern "js" fn random_uuid_available() -> Bool = "() => typeof globalThis.crypto?.randomUUID === 'function'"

///|
extern "js" fn random_uuid() -> String = "() => globalThis.crypto.randomUUID()"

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
fn reconcile_scan(
  entries : Array[@indexed_db.Entry],
) -> (SavedDocuments, Document?) {
  let mut documents = @sorted_map.SortedMap::empty()
  let mut accounts = @sorted_map.SortedMap::empty()
  let issues : Array[RepositoryIssue] = []
  let mut editing : DocumentId? = None
  for entry in entries {
    match entry {
      @indexed_db.Entry::StringRecord(key, encoded) =>
        if key == EDITING_DOCUMENT_KEY {
          editing = Some(DocumentId::parse(encoded)) catch { _ => None }
        } else if key.has_prefix(SOURCE_KEY_PREFIX) {
          match decode_document(key, encoded) {
            Some(doc) if !documents.contains(doc.id()) =>
              documents = documents.insert(doc.id(), doc)
            _ => issues.push(InvalidSource(key))
          }
        } else if key.has_prefix(REPLICA_KEY_PREFIX) {
          match decode_replica(key, encoded) {
            Some(replica) => {
              let (acc, id) = replica.identity()
              let group = accounts
                .get(acc)
                .unwrap_or(@sorted_map.SortedMap::empty())
              if group.contains(id) {
                issues.push(InvalidDocumentReplica(key))
              } else {
                accounts = accounts.insert(acc, group.insert(id, replica))
              }
            }
            None => issues.push(InvalidDocumentReplica(key))
          }
        } else if key.has_prefix("source/v") {
          issues.push(UnsupportedSourceSchema(key))
        } else {
          issues.push(UnknownRecord(key))
        }
      @indexed_db.Entry::UnsupportedValue(key) =>
        if key.has_prefix(SOURCE_KEY_PREFIX) {
          issues.push(InvalidSource(key))
        } else if key.has_prefix(REPLICA_KEY_PREFIX) {
          issues.push(InvalidDocumentReplica(key))
        } else if key != EDITING_DOCUMENT_KEY {
          issues.push(UnsupportedRecord(key))
        }
      @indexed_db.Entry::UnsupportedKey(pos) => issues.push(UnsupportedKey(pos))
    }
  }
  let saved : SavedDocuments = { documents, accounts, issues_value: issues, }
  let selected = match editing.bind(id => saved.find(id)) {
    Some(doc) => Some(doc)
    None => first_in_index(saved.all(), Document::index_key)
  }
  (saved, selected)
}

///|
fn scan(msg : @cmd.Emit[OpenResult]) -> @cmd.Cmd {
  document_store.entries(entries => {
    match entries {
      Ok(es) => {
        let (saved, selected) = reconcile_scan(es)
        msg(Ready(saved, selected))
      }
      Err(@indexed_db.ReadError::Unavailable) =>
        msg(OpenFailed(OpenFailure::StorageUnavailable))
      Err(Failed(_, _)) => msg(OpenFailed(OpenFailure::ReadFailed))
    }
  })
}

///|
pub fn open(msg : @cmd.Emit[OpenResult]) -> @cmd.Cmd {
  @cmd.perform(
    upgraded => {
      if upgraded {
        scan(msg)
      } else {
        msg(OpenFailed(StorageUnavailable))
      }
    },
    async fn() noraise { upgrade_storage().wait() catch { _ => false } },
  )
}

///|
fn replica_result(
  outcome : @indexed_db.WriteError?,
) -> Result[Unit, ReplicaFailure] {
  match outcome {
    None => Ok(())
    Some(@indexed_db.WriteError::Unavailable) =>
      Err(ReplicaFailure::StorageUnavailable)
    Some(@indexed_db.WriteError::QuotaExceeded) =>
      Err(ReplicaFailure::QuotaExceeded)
    Some(Failed(_, _)) => Err(ReplicaFailure::WriteFailed)
  }
}

///|
fn replica_mutations(write : ReplicaWrite) -> Array[@indexed_db.Mutation] {
  let replica = write.replica()
  let key = replica_key(replica.account(), replica.document_id())
  let set_rep = @indexed_db.Mutation::Set(key, encode_replica(replica))
  match write {
    Store(_) => [set_rep]
    Remove(_) => [@indexed_db.Mutation::Delete(key)]
    Fork(_, rec) =>
      [
        set_rep,
        @indexed_db.Mutation::Set(source_key(rec.id()), encode_document(rec)),
      ]
    PromoteSource(_) =>
      [set_rep, @indexed_db.Mutation::Delete(source_key(replica.document_id()))]
  }
}

///|
pub fn persist_replica_write(
  saved : SavedDocuments,
  write : ReplicaWrite,
  msg : @cmd.Emit[Result[Unit, ReplicaFailure]],
) -> @cmd.Cmd {
  ignore(saved.apply_replica_write(write)) catch {
    _ => return msg(Err(ReplicaFailure::InvalidReplica))
  }
  document_store.apply(replica_mutations(write), o => msg(replica_result(o)))
}

///|
pub fn EditingDocumentHint::remember(self : Self) -> @cmd.Cmd {
  document_store.set(EDITING_DOCUMENT_KEY, self.0.value(), _ => @cmd.none)
}

///|
pub fn save(
  saved : SavedDocuments,
  document : Document,
  msg : @cmd.Emit[SaveResult],
) -> @cmd.Cmd {
  guard saved.can_store(document.id()) else {
    return msg(SaveFailed(SaveFailure::InvalidSource))
  }
  document_store.set(source_key(document.id()), encode_document(document), o => {
    msg(
      match o {
        None => Stored(document)
        Some(@indexed_db.WriteError::Unavailable) =>
          SaveFailed(SaveFailure::StorageUnavailable)
        Some(@indexed_db.WriteError::QuotaExceeded) =>
          SaveFailed(SaveFailure::QuotaExceeded)
        Some(Failed(_, _)) => SaveFailed(SaveFailure::WriteFailed)
      },
    )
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
  document_store.delete(source_key(document_id), o => {
    msg(
      match o {
        None => Deleted(document_id)
        Some(@indexed_db.WriteError::Unavailable) =>
          DeleteFailed(DeleteFailure::StorageUnavailable)
        Some(@indexed_db.WriteError::QuotaExceeded) =>
          DeleteFailed(DeleteFailure::QuotaExceeded)
        Some(Failed(_, _)) => DeleteFailed(DeleteFailure::WriteFailed)
      },
    )
  })
}

///|
pub fn create(saved : SavedDocuments) -> CreateResult {
  guard random_uuid_available() else {
    return CreateFailed(DocumentIdentityUnavailable)
  }
  let id = DocumentId::parse(random_uuid()) catch {
    _ => return CreateFailed(DocumentIdentityUnavailable)
  }
  guard saved.find(id) is None && !saved.blocked(source_key(id)) else {
    return CreateFailed(DocumentIdentityUnavailable)
  }
  Created(id, ChangeTime::now())
}

///|
pub fn operation_id(msg : @cmd.Emit[OperationId?]) -> @cmd.Cmd {
  guard random_uuid_available() else { return msg(None) }
  let id = OperationId::parse(random_uuid()) catch { _ => return msg(None) }
  msg(Some(id))
}

///|
#derive(Eq, Debug)
pub struct LocalDeletion {
  write : ReplicaWrite
  priv live : DocumentReplica
  priv durable : DocumentReplica
}

///|
pub fn DocumentReplica::local_deletion(
  self : Self,
  durable : Self,
  working~ : Document,
) -> LocalDeletion raise DeletionUnavailable {
  let target = match self.edit(working) {
    Persist(w) => w.replica()
    Unchanged | Unavailable => self
  }
  { write: target.request_deletion(), live: self, durable, }
}

///|
pub fn LocalDeletion::after_commit(
  self : Self,
  stored : DocumentReplica,
) -> Self {
  { ..self, durable: stored, }
}

///|
pub fn LocalDeletion::restore(self : Self) -> DocumentReplica? {
  if self.live == self.durable {
    None
  } else if self.live.generation == self.durable.generation {
    Some(self.live.advance())
  } else {
    Some(self.live)
  }
}

///|
#derive(Eq, Debug)
pub(all) enum DeliveryReceipt {
  Accepted(OperationId, SavedRevision)
  Rejected(OperationId)
}

///|
pub fn DeliveryReceipt::apply(
  self : Self,
  replica : DocumentReplica,
) -> ReplicaWrite raise ReceiptMismatch {
  match self {
    Accepted(id, rev) => replica.acknowledge(id, rev)
    Rejected(id) => replica.reject_operation(id)
  }
}

///|
pub fn LocalDeletion::with_receipt(
  self : Self,
  receipt : DeliveryReceipt,
) -> Self raise ReceiptMismatch {
  {
    ..self,
    write: receipt.apply(self.write.replica()),
    live: receipt.apply(self.live).replica(),
  }
}

///|
pub fn ReplicaWrite::coalesce(
  self : Self,
  newer : ReplicaWrite,
) -> ReplicaWrite {
  match (self, newer) {
    (Fork(_, rec), Store(rep)) =>
      if rep.recovery_document_id() == Some(rec.id()) {
        Fork(rep, rec)
      } else {
        Store(rep)
      }
    (PromoteSource(_), Store(rep)) => PromoteSource(rep)
    (_, newer) => newer
  }
}
