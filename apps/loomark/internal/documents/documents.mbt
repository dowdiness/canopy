///|
pub fn Model::document(self : Self, key : Key) -> @source_repository.Document? {
  find_record(self.records, key).map(record => record.document)
}

///|
fn Model::activation_target(self : Self, record : Record) -> ActivationTarget {
  let resume_hint = match record.persistence {
    Source(_, _) | StartingSync(_, _, _) =>
      self.saved.editing_document_hint(record.document.id())
    Replica(_, _, _) | Forking(_, _) => None
  }
  { key: record.key(), document: record.document, resume_hint, }
}

///|
pub fn Model::selectable_document(self : Self, key : Key) -> ActivationTarget? {
  guard find_record(self.records, key) is Some(record) &&
    record.delete_status() != DeletePending else {
    return None
  }
  Some(self.activation_target(record))
}

///|
pub fn Model::is_composing(self : Self, key : Key) -> Bool {
  find_record(self.records, key)
  .map(record => is_composing(record.edit))
  .unwrap_or(false)
}

///|
pub fn Model::sync_start(
  self : Self,
  key : Key,
  account : @source_repository.AccountId,
) -> SyncStart {
  guard find_record(self.records, key) is Some(record) else {
    return Unavailable
  }
  self.record_sync_start(record, account)
}

///|
fn Model::record_sync_start(
  self : Self,
  record : Record,
  account : @source_repository.AccountId,
) -> SyncStart {
  match record.persistence {
    StartingSync(owner, _, _) if owner == account => Starting
    Source(Existing, Writable(Idle, None)) if record.edit is Idle &&
      self.saved.find(record.document.id()) == Some(record.document) &&
      self.saved.replica(account, record.document.id()) is None =>
      Ready({ key: record.key(), account, document: record.document, })
    _ => Unavailable
  }
}

///|
/// A remote action exists only while the working copy and observed head still
/// match the durable Replica from which that action was projected.
pub fn Model::remote_state(
  self : Self,
  replica : @source_repository.DocumentReplica,
  catalog_head : @source_repository.RemoteHead?,
) -> RemoteState {
  let key = Key::replica(replica.account(), replica.document_id())
  guard find_record(self.records, key) is Some(record) else {
    return Unavailable
  }
  self.record_remote_state(record, replica, catalog_head)
}

///|
fn Model::record_remote_state(
  self : Self,
  record : Record,
  replica : @source_repository.DocumentReplica,
  catalog_head : @source_repository.RemoteHead?,
) -> RemoteState {
  guard replica.live() is Some(live) else { return Unavailable }
  let knowledge = replica.remote_knowledge(catalog_head)
  let relation = live.relation(record.document, knowledge)
  let action = if record.persistence is Replica(account, ReplicaAvailable, Idle) &&
    account == replica.account() &&
    self.visible_account == Some(account) &&
    replica.document() == Some(record.document) &&
    record.edit is Idle &&
    self.saved.replica(account, replica.document_id()) == Some(replica) &&
    replica.remote_update() is Some(update) &&
    knowledge.head() == Some(update.head()) {
    Some({ key: record.key(), version: record.version, update, })
  } else {
    None
  }
  match (relation, action) {
    (@source_repository.Relation::RemoteAhead, Some(action)) =>
      UpdateAvailable(action)
    (DeletedRemotely, Some(action)) => DeletionAvailable(action)
    (Current, _) => Current
    (LocalAhead, _) => LocalAhead
    (RemoteAhead, _) => RemoteAhead
    (Concurrent, _) => Concurrent
    (Diverged, _) => Diverged
    (DeletedRemotely, _) => DeletedRemotely
    (Unavailable, _) => Unavailable
  }
}

///|
pub fn Model::accept_remote(
  self : Self,
  replica : @source_repository.DocumentReplica,
  catalog_head : @source_repository.RemoteHead?,
  action : AcceptRemote,
) -> RemoteAcceptance raise ActionError {
  let key = Key::replica(replica.account(), replica.document_id())
  guard locate_record(self.records, key) is Some((index, record)) else {
    raise ExpiredAction
  }
  let current = match self.record_remote_state(record, replica, catalog_head) {
    UpdateAvailable(current) | DeletionAvailable(current) => current
    _ => raise ExpiredAction
  }
  guard current == action else { raise ExpiredAction }
  let write = action.update.accept()
  let accepted = write.replica()
  let (self, version) = allocate_working_copy_version(self)
  match action.update.remote() {
    @source_repository.RemoteDocument::Present(_, _) => {
      guard accepted.document() is Some(document) else { raise ExpiredAction }
      let records = replace_at(self.records, index, {
        document,
        version,
        persistence: Replica(replica.account(), ReplicaAvailable, Idle),
        edit: Idle,
        lead_source: Available(document.text()),
      })
      Opened({ ..self, records, }, { key, document, resume_hint: None, }, write)
    }
    Deleted(_) =>
      Removed(
        { ..self, records: remove_record(self.records, action.key), },
        write,
      )
    Missing => raise ExpiredAction
  }
}

///|
pub fn StartSync::account(self : Self) -> @source_repository.AccountId {
  self.account
}

///|
pub fn StartSync::document_id(self : Self) -> @source_repository.DocumentId {
  self.document.id()
}

///|
/// The first listed document in the Document index other than `excluding`.
pub fn Model::next_document(self : Self, excluding : Key) -> ActivationTarget? {
  let candidates = self.records
    .iter()
    .filter(record => {
      record.key() != excluding &&
      record.delete_status() != DeletePending &&
      self.listed_source(record) is Some(_)
    })
  @source_repository.first_in_index(candidates, record => {
    record.document.index_key()
  }).map(record => self.activation_target(record))
}

///|
pub fn Model::snapshot(self : Self) -> @source_repository.SavedDocuments {
  self.saved
}

///|
pub fn Model::text(self : Self, key : Key) -> String? {
  self.document(key).map(document => document.text())
}

///|
pub fn Model::is_ephemeral_new(self : Self, key : Key) -> Bool {
  find_record(self.records, key)
  .map(record => record.persistence is Source(EphemeralNew, _))
  .unwrap_or(false)
}

///|
/// Release the previous editor's untouched New after a successful switch.
pub fn Model::discard_untouched(self : Self, key : Key) -> Self {
  guard find_record(self.records, key) is Some(record) &&
    record.lead_source is Unlisted &&
    record.persistence is Source(EphemeralNew, _) else {
    return self
  }
  { ..self, records: remove_record(self.records, key), }
}

///|
fn Model::record_save_status(self : Self, record : Record) -> SaveStatus {
  if record.has_source_write() || record.pending_window() is Some(_) {
    return Unsaved
  }
  if record.save_failure() is Some(failure) {
    return SaveFailed(failure)
  }
  match record.persistence {
    Forking(_, _) => Unsaved
    Source(EphemeralNew, _) => Clean
    Source(_, _) | StartingSync(_, _, _) =>
      if self.saved.find(record.document.id()) == Some(record.document) {
        Clean
      } else {
        Unsaved
      }
    Replica(account, _, _) =>
      if self.saved
        .replica(account, record.document.id())
        .map(replica => replica.document() == Some(record.document))
        .unwrap_or(false) {
        Clean
      } else {
        Unsaved
      }
  }
}

///|
pub fn Model::save_status(self : Self, key : Key) -> SaveStatus? {
  find_record(self.records, key).map(record => self.record_save_status(record))
}

///|
pub fn Model::replica_owner(
  self : Self,
  key : Key,
) -> (@source_repository.AccountId, @source_repository.DocumentId)? {
  match find_record(self.records, key) {
    Some(record) =>
      match record.persistence {
        Replica(account, _, _) => Some((account, record.document.id()))
        Forking(ownership, _) => Some((ownership.account, ownership.original))
        Source(_, _) | StartingSync(_, _, _) => None
      }
    None => None
  }
}

///|
pub fn Model::delete_status(self : Self, key : Key) -> DeleteStatus? {
  find_record(self.records, key).map(record => record.delete_status())
}

///|
fn Model::listed_source(self : Self, record : Record) -> String? {
  guard self.record_is_visible(record) &&
    record.lead_source is Available(source) else {
    return None
  }
  Some(source)
}

///|
/// Text accepted for listing, independent of the current save or IME state.
pub fn Model::settled_text(self : Self, key : Key) -> String? {
  find_record(self.records, key).bind(record => self.listed_source(record))
}

///|
fn Model::excludes_preview(
  self : Self,
  replica : @source_repository.DocumentReplica,
) -> Bool {
  self.visible_account != Some(replica.account()) || replica.document() is None
}

///|
/// Resolve a single URL without building the entire catalog projection.
pub fn Model::is_listed(self : Self, key : Key, in_catalog~ : Bool) -> Bool {
  if find_record(self.records, key) is Some(record) {
    return self.listed_source(record) is Some(_)
  }
  guard in_catalog && key is Replica(account, id) else { return false }
  match self.saved.replica(account, id) {
    Some(replica) => !self.excludes_preview(replica)
    None => true
  }
}

///|
/// Catalog previews bridge the gap between a first durable write and opening
/// its working copy. Never replace an existing record (even a hidden one)
/// with a preview, or resurrect a deleted replica from an older catalog.
pub fn Model::catalog_exclusions(
  self : Self,
  account : @source_repository.AccountId,
) -> Array[@source_repository.DocumentId] {
  let excluded = []
  let replicas = self.saved.replicas_for(account)
  if replicas.is_empty() {
    return excluded
  }
  replicas.each((id, replica) => {
    if self.excludes_preview(replica) {
      excluded.push(id)
    }
  })
  for record in self.records {
    if record.persistence is Replica(owner, _, _) && owner == account {
      excluded.push(record.document.id())
    }
  }
  excluded
}

///|
/// The documents listed in the Document index, in no particular order.
pub fn Model::recent(self : Self) -> Array[ListedDocument] {
  self.records.filter_map(record => {
    guard self.listed_source(record) is Some(source) else { return None }
    Some({
      key: record.key(),
      source,
      index_text: if is_composing(record.edit) {
        source
      } else {
        record.document.text()
      },
      save_status: self.record_save_status(record),
      delete_status: record.delete_status(),
      index_key: record.document.index_key(),
    })
  })
}

///|
pub fn Model::pending_edits(self : Self) -> Array[(Key, Int32)] {
  self.records.filter_map(record => {
    match record.edit {
      Waiting(revision) if record.delete_status() != DeletePending =>
        Some((record.key(), revision))
      _ => None
    }
  })
}
