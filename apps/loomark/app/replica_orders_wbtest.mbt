///|
fn replica_editor(
  saved : @source_repository.SavedDocuments,
  key : @documents.Key,
  sync : @sync.State,
) -> Model {
  guard key is Replica(account, _) else { abort("replica key") }
  test_model(
    Editing({
      ..test_editing(),
      activation: { key, generation: 0, },
      documents: @documents.Model(saved).project_account(account),
    }),
    sync,
  )
}

///|
fn type_replica(model : Model, text : String, at : Double) -> Model {
  test_root_update(
    model,
    TextChanged(
      0,
      @text_change.TextChange::ReplaceAll(text),
      test_change_time(at),
    ),
  ).0
}

///|
fn lose_session(model : Model) -> Model raise {
  let (sync, lookup) = model.sync().begin_lookup()
  test_root_update(
    model.with_sync(sync),
    Sync(AccountResolved(lookup, SignedOut)),
  ).0
}

///|
extern "js" fn capture_retry_requests(record : (String) -> Unit) -> () -> Unit =
  #| record => {
  #|   const original = globalThis.fetch;
  #|   globalThis.fetch = async (url, options = {}) => {
  #|     const account = new Headers(options.headers).get("X-Loomark-Account");
  #|     record(`${options.method ?? "GET"} ${url} ${account}`);
  #|     return new Response(null, { status: 503 });
  #|   };
  #|   return () => { globalThis.fetch = original; };
  #| }

///|
async test "a late first save and its duplicate preserve another remote document's selection" {
  let account = sync_test_account("account")
  let a = document_id("remote-a")
  let b = document_id("remote-b")
  let key_a = @documents.Key::replica(account, a)
  let key_b = @documents.Key::replica(account, b)
  fn body(
    text : String,
    at : Double,
  ) -> @source_repository.RemoteDocument raise {
    Present(
      @source_repository.SavedRevision::parse(1),
      @source_repository.Content(text, test_change_time(at)),
    )
  }
  let body_a = body("first", 0)
  let body_b = body("second", 1)
  let entry_a = body_a.entry(a).unwrap()
  let entry_b = body_b.entry(b).unwrap()
  let editing = {
    ..test_editing(),
    documents: @documents.Model(test_snapshot()).project_account(account),
  }
  let initial = test_model(Editing(editing), discovered_sync(account, entry_a))
  let index = return_to_index(initial, editing)
  let (opening, read_a) = select_remote(index, key_a, entry_a)
  let (held, write_a) = receive_open(opening, read_a, body_a)
  let receipt = Msg::Sync(ReplicaWriteCompleted(write_a.unwrap(), Ok(())))
  let (pending, read_b) = select_remote(
    discover_entry(held, account, entry_b),
    key_b,
    entry_b,
  )
  let (saving, write_b) = receive_open(pending, read_b, body_b)
  let done = store_sync_attempt(saving, write_b.unwrap()).0
  let failed = test_root_update(
      pending,
      Sync(OpenCompleted(read_b, Unavailable)),
    ).0
  guard selection_activity(failed) is Retryable(retry) else {
    fail("missing B retry")
  }
  let (retried, cmd) = test_root_update(failed, RetrySelection(retry))
  let requests = []
  {
    let restore = capture_retry_requests(request => requests.push(request))
    defer restore()
    @testing.run_cmd(cmd)
  }
  assert_eq(requests, ["GET /api/documents/\{b.value()} \{account.value()}"])
  assert_true(done.screen == Writing(AtDocument(key_b)))
  assert_true(selection_activity(done) is Idle)
  for start in [pending, saving, retried] {
    assert_true(selection_activity(start) is Working)
  }
  fn check(phase : String, start : Model) -> Unit raise {
    let activity = selection_activity(start)
    if !(activity is Idle) {
      assert_true(
        start.sync().selection() is Some(s) && s.document_id == b,
        msg=phase,
      )
      assert_true(
        start.screen is Browsing({ position: OpeningLink(k), .. }) && k == key_b,
        msg=phase,
      )
    }
    guard start.page is Editing(before) else { fail(phase) }
    let snapshot = before.documents.snapshot()
    let (after, first) = test_root_update(start, receipt)
    let (again, duplicate) = test_root_update(after, receipt)
    assert_eq(snapshot.replica(account, a), None, msg=phase)
    assert_eq(again.replication, after.replication, msg=phase)
    assert_eq(
      again.page.saved_documents(),
      after.page.saved_documents(),
      msg=phase,
    )
    for (model, command) in [(after, first), (again, duplicate)] {
      assert_true(model.screen == start.screen, msg=phase)
      assert_false(@debug.to_string(command).contains("Nav"), msg=phase)
      guard model.page is Editing(page) else { fail(phase) }
      let saved = page.documents.snapshot()
      assert_true(saved.replica(account, a) is Some(_), msg=phase)
      assert_eq(
        saved.replica(account, b),
        snapshot.replica(account, b),
        msg=phase,
      )
      assert_eq(page.activation.key, before.activation.key, msg=phase)
      assert_eq(model.sync().selection(), start.sync().selection(), msg=phase)
      assert_eq(selection_activity(model), activity, msg=phase)
      let rows = listed_documents(model, page)
      for key in [key_a, key_b] {
        assert_true(is_listed(model, page, key), msg=phase)
        let hits = rows.filter(row => row.1.docid() == key)
        assert_eq(hits.length(), 1, msg=phase)
      }
    }
  }
  check("fetch", pending)
  check("store", saving)
  check("failure", failed)
  check("retry", retried)
  check("active", done)
}

///|
test "return to in-flight text persists the latest change time and releases sign-in" {
  let account = @source_repository.AccountId::parse("account")
  let key = @documents.Key::replica(account, document_id("one"))
  let model = replica_editor(
    test_synced_snapshot(account),
    key,
    current_sync(account),
  )
  let (saving, edit) = make_replica_eligible(type_replica(model, "new", 1), key)
  let (_, active) = begin_replica(model, account, edit.document())
  let (latest, _) = make_replica_eligible(
    type_replica(type_replica(saving, "other", 2), "new", 3),
    key,
  )
  let (waiting, _) = start_sign_in(lose_session(latest))
  let (advanced, next) = store_sync_attempt(waiting, active)
  guard next is Some(next) else { fail("latest content needs a write") }
  let (done, tail) = store_sync_attempt(advanced, next)
  assert_eq(tail, None)
  let documents = done.page.documents_state().unwrap()
  let reopened = @documents.Model(documents.snapshot())
  assert_eq(reopened.document(key).unwrap().changed_at(), test_change_time(3))
  assert_true(documents.save_status(key) is Some(Clean))
  assert_true(done.sign_in.connecting_request() is Some(_))
}

///|
test "an offered sign-in cannot replay deletion during newer composition" {
  let (deleting, attempt, key) = begin_active_replica_deletion()
  let (failed, _) = test_root_update(
    deleting,
    Sync(
      ReplicaWriteCompleted(attempt, Err(@source_repository.StorageUnavailable)),
    ),
  )
  let offline = lose_session(failed)
  guard account_controls_input(offline).sign_in is @sign_in.Available(start) else {
    fail("sign-in")
  }
  let (composing, _) = test_root_update(offline, CompositionStarted(0))
  let edited = type_replica(composing, "変更中", 3)
  let (waiting, _) = test_root_update(edited, SignIn(@sign_in.Invoke(start)))
  assert_true(waiting.sign_in.is_saving_changes())
  assert_true(waiting.replication.persistence().pending_writes().next() is None)
  let (ended, _) = test_root_update(waiting, CompositionEnded(0))
  let document = ended.page.documents_state().unwrap().document(key).unwrap()
  assert_eq(document.text(), "変更中")
  let (_, write) = begin_replica(
    waiting,
    attempt.write().replica().account(),
    document,
  )
  let (done, _) = store_sync_attempt(ended, write)
  assert_eq(
    @documents.Model(done.page.saved_documents().unwrap()).text(key),
    Some("変更中"),
  )
  assert_true(done.sign_in.connecting_request() is Some(_))
}

///|
test "late delivery cannot delete the restored working copy" {
  let account = @source_repository.AccountId::parse("account")
  let (saved, replica) = pending_sync_snapshot(account)
  let key = @documents.Key::replica(account, replica.document_id())
  guard current_sync(account).advance(replica)
    is (sync, Some(Deliver(delivery, _))) else {
    fail("delivery")
  }
  let model = replica_editor(saved, key, sync)
  let (confirm, _) = test_root_update(model, DeleteRequested(key))
  let (deleting, _) = test_root_update(confirm, DeleteConfirmed(key))
  let (_, attempt) = model.replication
    .persistence()
    .submit(replica.request_deletion())
  let (failed, _) = test_root_update(
    deleting,
    Sync(
      ReplicaWriteCompleted(
        attempt.unwrap(),
        Err(@source_repository.StorageUnavailable),
      ),
    ),
  )
  let edited = type_replica(failed, "latest", 12)
  let result = @replication.DeliveryResult::Acknowledged(
    @source_repository.SavedRevision::parse(1),
  )
  guard edited.replication.finish_delivery(saved, delivery, result)
    is (_, Some(Persist(receipt))) else {
    fail("receipt")
  }
  let (storing, _) = test_root_update(
    edited,
    Sync(DeliveryCompleted(delivery, result)),
  )
  let (done, _) = store_sync_attempt(storing, receipt)
  assert_eq(done.page.documents_state().unwrap().text(key), Some("latest"))
  let (saving, edit) = make_replica_eligible(done, key)
  let (_, write) = begin_replica(done, account, edit.document())
  let (stored, _) = store_sync_attempt(saving, write)
  assert_eq(
    @documents.Model(stored.page.saved_documents().unwrap()).text(key),
    Some("latest"),
  )
}

///|
test "account resume retries accepted remote deletion without an editor record" {
  let account = @source_repository.AccountId::parse("account")
  let saved = test_synced_snapshot(account)
  let id = document_id("one")
  let replica = saved.replica(account, id).unwrap()
  let rev = @source_repository.SavedRevision::parse(2)
  guard replica.reconcile(Deleted(rev)) is Persist(write) else {
    fail("reconcile")
  }
  let saved = saved.apply_replica_write(write)
  let sync = discovered_sync(account, Deleted(id, rev))
  let key = @documents.Key::replica(account, id)
  let model = replica_editor(saved, key, sync)
  let docs = model.page.documents_state().unwrap()
  let head = sync.remote_head(id)
  guard docs.remote_state(write.replica(), head) is DeletionAvailable(action) else {
    fail("action")
  }
  guard docs.accept_remote(write.replica(), head, action)
    is Removed(_, tombstone) else {
    fail("remove")
  }
  let (_, attempt) = model.replication.persistence().submit(tombstone)
  let (removed, _) = test_root_update(model, AcceptRemote(action))
  let (failed, _) = test_root_update(
    removed,
    Sync(
      ReplicaWriteCompleted(
        attempt.unwrap(),
        Err(@source_repository.StorageUnavailable),
      ),
    ),
  )
  assert_eq(failed.page.documents_state().unwrap().text(key), None)
  guard failed.replication.settle_account(saved, account, retry_failed=true)
    is (replication, [Persist(retry)]) else {
    fail("retry")
  }
  let (done, _) = store_sync_attempt({ ..failed, replication, }, retry)
  assert_true(
    done.page
    .saved_documents()
    .unwrap()
    .replica(account, id)
    .unwrap()
    .is_deleted(),
  )
  // A stale catalog must not turn a durable tombstone into a preview.
  guard done.page is Editing(editing) else { fail("editing") }
  let stale = test_model(
    done.page,
    discovered_sync(
      account,
      Present(
        id,
        @source_repository.SavedRevision::parse(1),
        "old",
        test_change_time(0),
      ),
    ),
  )
  assert_false(is_listed(stale, editing, key))
  assert_false(
    listed_documents(stale, editing).iter().any(row => row.1.docid() == key),
  )
}

///|
test "a conflict read started before deletion cannot replace pending deletion" {
  let account = @source_repository.AccountId::parse("account")
  let (saved, replica) = pending_sync_snapshot(account)
  let key = @documents.Key::replica(account, replica.document_id())
  guard current_sync(account).advance(replica)
    is (sync, Some(Deliver(delivery, _))) else {
    fail("delivery")
  }
  guard sync.revision_conflict(replica, delivery).advance(replica)
    is (reading, Some(GetRemote(read))) else {
    fail("conflict read")
  }
  let initial = replica_editor(saved, key, reading)
  let remote = @source_repository.RemoteDocument::Present(
    @source_repository.SavedRevision::parse(1),
    @source_repository.Content("server", test_change_time(4)),
  )
  for queued in [false, true] {
    let (before, active) = if queued {
      let (saving, edit) = make_replica_eligible(
        type_replica(initial, "local edit", 1),
        key,
      )
      (saving, begin_replica(initial, account, edit.document()).1)
    } else {
      (
        initial,
        initial.replication.persistence().submit(replica.request_deletion()).1.unwrap(),
      )
    }
    let (confirm, _) = test_root_update(before, DeleteRequested(key))
    let (deleting, _) = test_root_update(confirm, DeleteConfirmed(key))
    let (late, _) = test_root_update(
      deleting,
      Sync(RemoteCompleted(read, Found(remote))),
    )
    assert_eq(late.replication, deleting.replication)
    let (failed, _) = test_root_update(
      late,
      Sync(
        ReplicaWriteCompleted(
          active,
          Err(@source_repository.StorageUnavailable),
        ),
      ),
    )
    assert_true(
      failed.page.documents_state().unwrap().delete_status(key)
      is Some(DeletePersistenceFailed(_)),
    )
    if !queued {
      let undo = type_replica(type_replica(failed, "temp", 5), "local", 6)
      let (resumed, edit) = make_replica_eligible(undo, key)
      assert_eq(Some(edit.document()), replica.document())
      assert_true(
        resumed.replication.persistence().pending_writes().next() is None,
      )
      assert_true(resumed.sync().activity(replica) is Working)
      let (stale, _) = test_root_update(
        resumed,
        Sync(RemoteCompleted(read, Found(remote))),
      )
      assert_eq(stale.replication, resumed.replication)
    }
    let (stored, next) = store_sync_attempt(late, active)
    let done = match next {
      Some(next) => store_sync_attempt(stored, next).0
      None => stored
    }
    assert_eq(done.page.documents_state().unwrap().text(key), None)
  }
}

///|
test "unmounted failed deletion survives a late receipt until explicitly retried" {
  let account = @source_repository.AccountId::parse("account")
  let (_, replica) = pending_sync_snapshot(account)
  let saved = @source_repository.SavedDocuments::from_documents([
      documents_test_document("two", "other"),
    ])
    .unwrap()
    .apply_replica(replica)
  let key = @documents.Key::replica(account, replica.document_id())
  guard current_sync(account).advance(replica)
    is (sync, Some(Deliver(delivery, _))) else {
    fail("delivery")
  }
  let model = test_model(
    Editing({
      ..test_editing(),
      activation: { key: source_key("two"), generation: 0, },
      documents: @documents.Model(saved).project_account(account),
    }),
    sync,
  )
  let (confirm, _) = test_root_update(model, DeleteRequested(key))
  let (deleting, _) = test_root_update(confirm, DeleteConfirmed(key))
  let (_, attempt) = model.replication
    .persistence()
    .submit(replica.request_deletion())
  let (failed, _) = test_root_update(
    deleting,
    Sync(
      ReplicaWriteCompleted(
        attempt.unwrap(),
        Err(@source_repository.StorageUnavailable),
      ),
    ),
  )
  let result = @replication.DeliveryResult::Acknowledged(
    @source_repository.SavedRevision::parse(1),
  )
  guard failed.replication.finish_delivery(saved, delivery, result)
    is (_, Some(Persist(receipt))) else {
    fail("receipt")
  }
  let (storing, _) = test_root_update(
    failed,
    Sync(DeliveryCompleted(delivery, result)),
  )
  let (done, _) = store_sync_attempt(storing, receipt)
  let documents = done.page.documents_state().unwrap()
  assert_true(documents.delete_status(key) is Some(DeletePersistenceFailed(_)))
  guard documents.save_changes().effects is [DeleteReplica(edit)] else {
    fail("retry")
  }
  assert_eq(edit.durable().baseline_revision(), 1.0)
}

///|
fn fail_local_delete(model : Model, key : @documents.Key) -> Model raise {
  guard key is Replica(account, id) else { fail("replica") }
  let docs = model.page.documents_state().unwrap()
  let (_, effect) = model.replication.delete_local(
    docs.snapshot().replica(account, id).unwrap(),
    docs.document(key).unwrap(),
  )
  guard effect is Some(Persist(attempt)) else { fail("local deletion") }
  let (asked, _) = test_root_update(model, DeleteRequested(key))
  let (pending, _) = test_root_update(asked, DeleteConfirmed(key))
  let (failed, _) = test_root_update(
    pending,
    Sync(ReplicaWriteCompleted(attempt, Err(StorageUnavailable))),
  )
  assert_true(
    failed.page.documents_state().unwrap().delete_status(key)
    is Some(DeletePersistenceFailed(_)),
  )
  failed
}

///|
test "eligible replica edits resume whichever comes first: composition end or deletion failure" {
  let account = @source_repository.AccountId::parse("account")
  let id = document_id("one")
  let key = @documents.Key::replica(account, id)
  let saved = test_synced_snapshot(account)
  let initial = replica_editor(saved, key, current_sync(account))
  let edited = type_replica(initial, "confirmed", 4)
  let revision = pending_revision(edited.page.documents_state().unwrap(), key)
  let (composing, _) = test_root_update(edited, CompositionStarted(0))
  let (quiet, _) = test_root_update(composing, ApplyPendingEdit(key, revision))
  let docs = quiet.page.documents_state().unwrap()
  let durable = saved.replica(account, id).unwrap()
  let working = docs.document(key).unwrap()
  guard quiet.replication.delete_local(durable, working)
    is (_, Some(Persist(attempt))) else {
    fail("delete")
  }
  let (asked, _) = test_root_update(quiet, DeleteRequested(key))
  let (pending, _) = test_root_update(asked, DeleteConfirmed(key))
  let failure = Msg::Sync(
    ReplicaWriteCompleted(attempt, Err(StorageUnavailable)),
  )
  let end = Msg::CompositionEnded(0)
  for (first, second) in [(failure, end), (end, failure)] {
    let (waiting, _) = test_root_update(pending, first)
    assert_false(
      waiting.replication
      .pending(account, id)
      .map(r => r.document() == Some(working))
      .unwrap_or(false),
    )
    let (resumed, _) = test_root_update(waiting, second)
    let docs = resumed.page.documents_state().unwrap()
    assert_false(docs.is_composing(key))
    assert_true(docs.delete_status(key) is Some(DeletePersistenceFailed(_)))
    assert_true(resumed.replication.status(account, id) is Persisting)
    assert_eq(resumed.replication.head(durable).document(), Some(working))
  }
}

///|
test "account recovery cannot publish composition or undone text after failed deletion" {
  let account = @source_repository.AccountId::parse("account")
  let id = document_id("one")
  let key = @documents.Key::replica(account, id)
  let saved = test_synced_snapshot(account)
  let initial = replica_editor(saved, key, current_sync(account))
  let (sync, lookup) = initial.sync().begin_lookup()
  let model = initial.with_sync(sync)
  let (composing, _) = test_root_update(model, CompositionStarted(0))
  let ime = fail_local_delete(type_replica(composing, "未確定", 4), key)
  let edited = fail_local_delete(type_replica(model, "intermediate", 1), key)
  let undo = type_replica(edited, "one", 2)
  for
    (before, text, composing) in [
      (ime, "未確定", true),
      (undo, "one", false),
    ] {
    let (resumed, _) = test_root_update(
      before,
      Sync(AccountResolved(lookup, @sync.Resolved(account, "Writer"))),
    )
    let docs = resumed.page.documents_state().unwrap()
    assert_eq(docs.text(key), Some(text))
    assert_eq(docs.is_composing(key), composing)
    assert_eq(resumed.replication.status(account, id), Current)
    let durable = docs.snapshot().replica(account, id).unwrap()
    assert_eq(durable.document().unwrap().text(), "one")
    assert_true(resumed.sync().activity(durable) is Idle)
  }
}

///|
test "only a new edit can dismiss a failed deletion, not a pre-delete autosave" {
  let account = @source_repository.AccountId::parse("account")
  let key = @documents.Key::replica(account, document_id("one"))
  let model = replica_editor(
    test_synced_snapshot(account),
    key,
    current_sync(account),
  )
  let edited = type_replica(model, "before delete", 1)
  let rev = pending_revision(edited.page.documents_state().unwrap(), key)
  let failed = fail_local_delete(edited, key)
  for event in [Msg::ApplyPendingEdit(key, rev), VisibilityChanged(true)] {
    let (after, _) = test_root_update(failed, event)
    assert_true(
      after.page.documents_state().unwrap().delete_status(key)
      is Some(DeletePersistenceFailed(_)),
    )
    let changed = type_replica(after, "new text", 2)
    assert_true(
      changed.page.documents_state().unwrap().delete_status(key)
      is Some(Deletable),
    )
  }
  assert_true(
    failed.page.documents_state().unwrap().save_changes().effects
    is [DeleteReplica(_)],
  )
}

///|
test "a refused recovery cannot strand a later conflicting edit" {
  let account = @source_repository.AccountId::parse("account")
  let key = @documents.Key::replica(account, document_id("one"))
  let saved = test_synced_snapshot(account)
  let base = saved.replica(account, document_id("one")).unwrap()
  let remote = @source_repository.RemoteDocument::Present(
    @source_repository.SavedRevision::parse(2),
    @source_repository.Content("remote", test_change_time(1)),
  )
  guard replica_edit(base, "local").reconcile(remote) is Persist(divergence) else {
    fail("divergence")
  }
  let saved = saved.apply_replica_write(divergence)
  let initial = replica_editor(saved, key, current_sync(account))
  let failed = fail_local_delete(initial, key)
  guard failed.replication.settle_account(saved, account, retry_failed=true)
    is (state, [Network(CreateRecovery(attempt))]) else {
    fail("recovery")
  }
  let event = Msg::Sync(
    RecoveryCreated(
      attempt,
      Created(document_id("recovery"), test_change_time(2)),
    ),
  )
  let (after, _) = test_root_update({ ..failed, replication: state, }, event)
  assert_false(after.sync().activity(divergence.replica()) is Working)
  let undo = type_replica(type_replica(after, "temp", 3), "local", 4)
  let (unchanged, edit) = make_replica_eligible(undo, key)
  assert_eq(Some(edit.document()), divergence.replica().document())
  assert_true(
    unchanged.page.documents_state().unwrap().delete_status(key)
    is Some(Deletable),
  )
  assert_true(
    unchanged.replication.persistence().pending_writes().next() is None,
  )
  assert_true(unchanged.sync().activity(divergence.replica()) is Working)
  let (saving, edit) = make_replica_eligible(
    type_replica(after, "even newer", 3),
    key,
  )
  let (_, write) = begin_replica(after, account, edit.document())
  let (done, _) = store_sync_attempt(saving, write)
  let latest = done.page
    .saved_documents()
    .unwrap()
    .replica(account, document_id("one"))
    .unwrap()
  assert_true(latest.directive() is RecoveryRequired)
  assert_true(done.sync().activity(latest) is Working)
  let (stale, _) = test_root_update(done, event)
  assert_eq(stale.replication, done.replication)
  assert_eq(stale.page.documents_state().unwrap().text(key), Some("even newer"))
}

///|
test "failed deletion preserves Undo behind an uncommitted preparation" {
  let account = @source_repository.AccountId::parse("account")
  let id = document_id("one")
  let key = @documents.Key::replica(account, id)
  let saved = test_synced_snapshot(account)
  let original = saved.replica(account, id).unwrap()
  let b = replica_edit(original, "B")
  let saved = saved.apply_replica(b)
  let initial = replica_editor(saved, key, current_sync(account))
  guard initial.replication.settle_replica(b)
    is (state, Some(Network(CreateOperation(plan)))) else {
    fail("plan")
  }
  let (protocol, write) = state
    .protocol()
    .prepared(plan, b, sync_operation_id())
  guard state.with_protocol(protocol).submit(write)
    is (replication, Some(Persist(first))) else {
    fail("prepare")
  }
  let (undo, edit) = make_replica_eligible(
    type_replica({ ..initial, replication, }, "one", 5),
    key,
  )
  assert_eq(Some(edit.document()), original.document())
  assert_eq(undo.replication.head(b).document(), original.document())
  let (asked, _) = test_root_update(undo, DeleteRequested(key))
  let (pending, _) = test_root_update(asked, DeleteConfirmed(key))
  let (advanced, next) = store_sync_attempt(pending, first)
  guard next is Some(deletion) && deletion.write().replica().is_deleting() else {
    fail("queued delete")
  }
  let (failed, _) = test_root_update(
    advanced,
    Sync(ReplicaWriteCompleted(deletion, Err(StorageUnavailable))),
  )
  assert_true(
    failed.page.documents_state().unwrap().delete_status(key)
    is Some(DeletePersistenceFailed(_)),
  )
  assert_eq(failed.page.documents_state().unwrap().text(key), Some("one"))
  let saved = failed.page.saved_documents().unwrap()
  guard failed.replication.settle_account(saved, account, retry_failed=true)
    is (resumed, [Persist(restore)]) else {
    fail("resume must store the Undo before delivery")
  }
  let (restored, _) = store_sync_attempt(
    { ..failed, replication: resumed, },
    restore,
  )
  let reopened = restored.page
    .saved_documents()
    .unwrap()
    .replica(account, id)
    .unwrap()
  assert_eq(reopened.document(), original.document())
  assert_true(reopened.directive() is Synchronized)
  let (editing, changed) = make_replica_eligible(
    type_replica(failed, "C", 6),
    key,
  )
  let (_, save) = begin_replica(failed, account, changed.document())
  let (done, _) = store_sync_attempt(editing, save)
  let latest = done.page
    .saved_documents()
    .unwrap()
    .replica(account, id)
    .unwrap()
  assert_eq(latest.document().unwrap().text(), "C")
  assert_true(done.sync().activity(latest) is Working)
  assert_true(latest.directive() is CreateOperation(_))
}

///|
test "every save completion order preserves the last edit across sign-in" {
  let account = @source_repository.AccountId::parse("account")
  let key = @documents.Key::replica(account, document_id("one"))
  let initial = replica_editor(
    test_synced_snapshot(account),
    key,
    current_sync(account),
  )
  let (saving, edit) = make_replica_eligible(
    type_replica(initial, "first", 1),
    key,
  )
  let (_, first) = begin_replica(initial, account, edit.document())
  // Interleave the first commit with two edits and their autosave deadlines.
  for last in ["first", "別の本文", ""] {
    for position in 0..<=4 {
      let mut model = saving
      let mut active = Some(first)
      for step in 0..<=4 {
        if step == position {
          let (stored, next) = store_sync_attempt(model, first)
          model = stored
          active = next
        }
        match step {
          0 => model = type_replica(model, "middle", 2)
          2 => model = type_replica(model, last, 3)
          1 | 3 => {
            let (eligible, edit) = make_replica_eligible(model, key)
            if active is None {
              active = Some(begin_replica(model, account, edit.document()).1)
            }
            model = eligible
          }
          _ => ()
        }
      }
      let (waiting, _) = start_sign_in(lose_session(model))
      let (replayed, _) = test_root_update(
        waiting,
        Sync(
          ReplicaWriteCompleted(
            first,
            Err(@source_repository.StorageUnavailable),
          ),
        ),
      )
      assert_eq(replayed.replication, waiting.replication)
      let (stored, next) = store_sync_attempt(replayed, active.unwrap())
      let done = match next {
        None => stored
        Some(next) => store_sync_attempt(stored, next).0
      }
      let documents = done.page.documents_state().unwrap()
      let reopened = @documents.Model(documents.snapshot())
        .document(key)
        .unwrap()
      assert_eq(reopened.text(), last)
      // Undo restores a known timestamp only if the first commit was
      // already durable when the author returned to its text.
      let expected = if last == "first" && position <= 2 { 1.0 } else { 3.0 }
      assert_eq(reopened.changed_at(), test_change_time(expected))
      assert_true(documents.save_status(key) is Some(Clean))
      assert_true(
        done.replication.persistence().pending_writes().next() is None,
      )
      assert_true(done.sign_in.connecting_request() is Some(_))
    }
  }
}
