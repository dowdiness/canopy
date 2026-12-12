/// Shared fixtures and state extraction for document lifecycle tests.

///|
fn document_id(value : String) -> @source_repository.DocumentId {
  let mut hash = 0
  for byte in value {
    hash = (hash * 131 + byte.to_int()) % 65521
  }
  let hex = hash.to_string(radix=16)
  let id = "a0000000-0000-4000-8000-" +
    String::make(12 - hex.length(), '0') +
    hex
  @source_repository.DocumentId::parse(id) catch {
    _ => abort("invalid test document id")
  }
}

///|
fn source_key(value : String) -> Key {
  Key::source(document_id(value))
}

///|
fn account_id(value : String) -> @source_repository.AccountId {
  @source_repository.AccountId::parse(value) catch {
    _ => abort("invalid test account id")
  }
}

///|
fn documents_test_snapshot() -> @source_repository.SavedDocuments {
  @source_repository.SavedDocuments::from_documents([
    @source_repository.Document::create(
      document_id("one"),
      "one",
      test_change_time(0.0),
    ),
    @source_repository.Document::create(
      document_id("two"),
      "two",
      test_change_time(0.0),
    ),
  ]).unwrap()
}

///|
fn documents_test_document(
  id : String,
  text : String,
) -> @source_repository.Document {
  @source_repository.Document::create(
    document_id(id),
    text,
    test_change_time(0.0),
  )
}

///|
fn begin_sync_start(
  documents : Model,
  account : @source_repository.AccountId,
) -> (Model, @source_repository.DocumentReplica) {
  let action = match documents.sync_start(source_key("one"), account) {
    Ready(action) => action
    Starting | Unavailable => abort("source must be ready for sync")
  }
  let (documents, effects) = documents.start_sync(action) catch {
    _ => abort("valid sync start")
  }
  match effects {
    [StoreReplica(write)] => (documents, write.replica())
    _ => abort("sync start must submit promotion")
  }
}

///|
fn pending_revision(documents : Model, id : Key) -> Int32 {
  match find_record(documents.records, id).unwrap().edit {
    Waiting(revision) | ComposingWaiting(revision) => revision
    Idle | ComposingIdle | ComposingReady => abort("no pending revision")
  }
}

///|
fn has_pending(documents : Model, id : Key) -> Bool {
  match find_record(documents.records, id).unwrap().edit {
    Waiting(_) | ComposingWaiting(_) => true
    Idle | ComposingIdle | ComposingReady => false
  }
}

///|
test "source and account identities cannot collide" {
  let id = document_id("replica/9/account-a/6/shared")
  let account_a = account_id("account-a")
  let account_b = account_id("account-b")
  let source = Key::source(id)
  let replica_a = Key::replica(account_a, id)
  let replica_b = Key::replica(account_b, id)
  assert_true(source != replica_a)
  assert_true(replica_a != replica_b)
  assert_true(source.to_string() != replica_a.to_string())
  assert_true(replica_a.to_string() != replica_b.to_string())
}

///|
test "a key is parsed back from its text, and other text names no key" {
  let id = document_id("shared")
  // An account may hold the separator; its length says where it ends.
  for key in [Key::source(id), Key::replica(account_id("a/b"), id)] {
    assert_eq(Key::parse(key.to_string()), Some(key))
  }
  let text = Key::source(id).to_string()
  for
    other in [
      "",
      "source/",
      "source/36/",
      text + "x",
      text.exact_view(end=text.length() - 1).to_owned(),
      "source/36/not-a-document-id-not-a-document-i",
      "sources/36/" + id.value(),
      "replica/0//36/" + id.value(),
      "replica/2/a/b/36/" + id.value(),
    ] {
    assert_eq(Key::parse(other), None)
  }
}

///|
test "replica completion classifies promotion independently of a newer write" {
  let replica = @source_repository.DocumentReplica(
    account_id("account"),
    documents_test_document("one", "one"),
  )
  let promotion = replica.promote_source()
  let (lane, active) = @replica_persistence.State().submit(promotion)
  guard active is Some(active) else { fail("active promotion") }
  let (lane, next) = lane.submit(replica.store())
  guard next is None else { fail("newer write must wait") }
  let (_, completion) = lane.complete(active, Ok(()))
  guard completion is @replica_persistence.Completion::Superseded(_, _) else {
    fail("superseded promotion")
  }
  guard Msg::from_replica_completion(
      promotion,
      completion,
      Some(source_key("one")),
    )
    is Some(Promoted(write)) &&
    write == promotion else {
    fail("promotion must rekey even when superseded")
  }
}

///|
test "replica completion distinguishes current, superseded, and deletion failure" {
  let replica = @source_repository.DocumentReplica(
    account_id("account"),
    documents_test_document("one", "one"),
  )
  let write = replica.store()
  let mounted = Key::replica(replica.account(), replica.document_id())
  guard Msg::from_replica_completion(
      write,
      @replica_persistence.Completion::Current(write),
      Some(mounted),
    )
    is Some(ReplicaSettled(_, Some(key))) &&
    key == mounted else {
    fail("current completion must carry mounted identity")
  }
  let (lane, active) = @replica_persistence.State().submit(write)
  guard active is Some(active) else { fail("active write") }
  guard test_edit(replica, "queued edit") is Persist(queued) else {
    fail("edit")
  }
  let (lane, next) = lane.submit(queued)
  guard next is None else { fail("newer write must wait") }
  let (_, completion) = lane.complete(active, Ok(()))
  guard Msg::from_replica_completion(write, completion, Some(mounted))
    is Some(ReplicaAdvanced(_)) else {
    fail("superseded success cannot settle current working copy")
  }
  let deletion = replica.request_deletion()
  guard Msg::from_replica_completion(
      deletion,
      @replica_persistence.Completion::Failed(deletion, StorageUnavailable),
      Some(mounted),
    )
    is Some(ReplicaDeletionFailed(_, StorageUnavailable)) else {
    fail("deletion failure must be shown")
  }
  let (_, failure) = lane.complete(active, Err(StorageUnavailable))
  guard Msg::from_replica_completion(write, failure, Some(mounted)) is None else {
    fail("ordinary write failure stays with the persistence lane")
  }
}

///|
test "same document id remains isolated across source and accounts" {
  let id = document_id("shared")
  let account_a = account_id("account-a")
  let account_b = account_id("account-b")
  let saved = @source_repository.SavedDocuments::from_documents([
    @source_repository.Document::create(id, "source", test_change_time(0.0)),
  ]).unwrap()
  let saved = saved.apply_replica(
    @source_repository.DocumentReplica(
      account_a,
      @source_repository.Document::create(
        id,
        "account A",
        test_change_time(0.0),
      ),
    ),
  ) catch {
    _ => abort("valid account A replica")
  }
  let saved = saved.apply_replica(
    @source_repository.DocumentReplica(
      account_b,
      @source_repository.Document::create(
        id,
        "account B",
        test_change_time(0.0),
      ),
    ),
  ) catch {
    _ => abort("valid account B replica")
  }
  let source = Key::source(id)
  let replica_a = Key::replica(account_a, id)
  let replica_b = Key::replica(account_b, id)
  let state = Model(saved).project_account(account_a).project_account(account_b)
  guard (state.edit(replica_a, "edited A", test_change_time(0.0)) catch {
      _ => abort("unexpected edit error")
    })
    is Changed(transition) else {
    fail("replica edit")
  }
  let state = transition.model
  assert_eq(state.text(source), Some("source"))
  assert_eq(state.text(replica_a), Some("edited A"))
  assert_eq(state.text(replica_b), Some("account B"))
}
