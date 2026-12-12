///|
fn test_account() -> @source_repository.AccountId {
  @source_repository.AccountId::parse("account") catch {
    _ => abort("valid account")
  }
}

///|
fn test_document() -> @source_repository.Document {
  let id = @source_repository.DocumentId::parse(
    "10000000-0000-4000-8000-000000000001",
  ) catch {
    _ => abort("valid document id")
  }
  @source_repository.Document::create(id, "durable", test_change_time(0.0))
}

///|
fn test_protocol(account : @source_repository.AccountId) -> @sync.State {
  let (protocol, lookup) = @sync.State().begin_lookup() catch {
    _ => abort("initial lookup is available")
  }
  protocol.resolved(lookup, @sync.Resolved(account, "Writer")).0
}

///|
fn test_open_protocol(account : @source_repository.AccountId) -> @sync.State {
  let protocol = test_protocol(account)
  let (protocol, discovery) = protocol.begin_discovery()
  protocol.discovered(account, discovery.unwrap(), Some([remote_entry()])).0
}

///|
fn test_replica() -> @source_repository.DocumentReplica {
  @source_repository.DocumentReplica(test_account(), test_document())
}

///|
fn edited_write() -> @source_repository.ReplicaWrite {
  guard test_edit(test_replica(), "edited")
    is @source_repository.EditPlan::Persist(write) else {
    abort("edited replica")
  }
  write
}

///|
fn remote_entry() -> @source_repository.RemoteEntry {
  let revision = @source_repository.SavedRevision::parse(1.0) catch {
    _ => abort("valid revision")
  }
  @source_repository.RemoteEntry::Present(
    test_document().id(),
    revision,
    "Remote",
    test_change_time(0.0),
  )
}

///|
fn received_replica() -> @source_repository.DocumentReplica {
  let revision = @source_repository.SavedRevision::parse(1.0) catch {
    _ => abort("valid revision")
  }
  @source_repository.DocumentReplica::receive(
    test_account(),
    test_document(),
    revision,
  )
}

///|
fn edited_received_write() -> @source_repository.ReplicaWrite {
  guard test_edit(received_replica(), "edited")
    is @source_repository.EditPlan::Persist(write) else {
    abort("edited received replica")
  }
  write
}

///|
fn sending_replica() -> @source_repository.DocumentReplica {
  guard edited_received_write().replica().directive()
    is @source_repository.ReplicaDirective::CreateOperation(draft) else {
    abort("operation draft")
  }
  let operation = @source_repository.OperationId::parse(
    "20000000-0000-4000-8000-000000000001",
  ) catch {
    _ => abort("valid operation id")
  }
  draft.start(operation).replica()
}

///|
test "remote work cannot start before its replica write commits" {
  let account = test_account()
  let durable = test_replica()
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  let state = State(protocol=test_protocol(account))
  let (state, effect) = state.submit(edited_write())
  guard effect is Some(Persist(attempt)) else { fail("persistence effect") }
  assert_eq(state.settle_replica(durable).1, None)

  let (state, completion) = state.complete(attempt, Ok(()))
  guard completion is @replica_persistence.Completion::Current(write) else {
    fail("current replica")
  }
  let saved = saved.apply_replica_write(write)
  let committed = saved.replica(account, test_document().id()).unwrap()
  guard state.settle_replica(committed).1
    is Some(Network(@sync.Action::CreateOperation(attempt))) else {
    fail("network effect")
  }
  assert_eq(attempt.account(), account)
  assert_eq(attempt.document_id(), test_document().id())
}

///|
test "a durable remote selection is taken exactly once" {
  let account = test_account()
  let durable = received_replica()
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  let state = State(protocol=test_open_protocol(account))
  let (state, effect) = state.select(saved, test_document().id())
  assert_eq(effect, None)
  guard state.take_selection(saved) is (state, Some(opened), None) else {
    fail("durable open")
  }
  assert_eq(opened.replica(), durable)
  assert_eq(state.take_selection(saved).1, None)
}

///|
test "a remote selection cannot be taken from a busy Replica lane" {
  let account = test_account()
  let durable = received_replica()
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  let state = State(protocol=test_open_protocol(account))
  let (state, effect) = state.submit(edited_received_write())
  guard effect is Some(Persist(attempt)) else { fail("persistence effect") }
  let (state, selected) = state.select(saved, test_document().id())
  assert_eq(selected, None)
  assert_eq(state.take_selection(saved).1, None)

  let (state, completion) = state.complete(attempt, Ok(()))
  guard completion is @replica_persistence.Completion::Current(write) else {
    fail("current write")
  }
  let saved = saved.apply_replica_write(write)
  let (state, _) = state.settle_replica(write.replica())
  guard state.take_selection(saved) is (_, Some(opened), _) else {
    fail("open after durable completion")
  }
  assert_eq(opened.replica(), write.replica())
}

///|
test "remote selection resumes ordinary sync after the matching commit" {
  let account = test_account()
  let durable = test_replica()
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  let state = State(protocol=test_open_protocol(account))
  let (state, effect) = state.submit(edited_write())
  guard effect is Some(Persist(attempt)) else { fail("persistence effect") }
  let (state, selected) = state.select(saved, test_document().id())
  assert_eq(selected, None)

  let (state, _) = state.complete(attempt, Ok(()))
  guard state.settle_replica(attempt.write().replica()).1
    is Some(Network(@sync.GetRemote(open))) else {
    fail("ordinary sync")
  }
  assert_eq(open.account(), account)
  assert_eq(open.document_id(), test_document().id())
}

///|
test "remote selection retries failed Replica durability instead of reading" {
  let account = test_account()
  let durable = test_replica()
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  let state = State(protocol=test_open_protocol(account))
  let (state, effect) = state.submit(edited_write())
  guard effect is Some(Persist(attempt)) else { fail("persistence effect") }
  let (state, _) = state.complete(
    attempt,
    Err(@source_repository.ReplicaFailure::StorageUnavailable),
  )
  guard state.select(saved, test_document().id()).1 is Some(Persist(_)) else {
    fail("durability retry")
  }
}

///|
test "remote open retry creates a fresh network attempt" {
  let account = test_account()
  let saved = @source_repository.SavedDocuments::from_documents([]).unwrap()
  let state = State(protocol=test_open_protocol(account))
  guard state.select(saved, test_document().id())
    is (state, Some(Network(@sync.OpenRemote(first)))) else {
    fail("first open")
  }
  let protocol = state.protocol().open_failed(first) catch {
      _ => abort("active open")
    }
  guard protocol.selection_activity()
    is @sync.SelectionActivity::Retryable(retry) else {
    fail("retryable open")
  }
  guard state.with_protocol(protocol).retry_selection(saved, retry)
    is (retrying, Network(@sync.OpenRemote(second))) else {
    fail("retried open")
  }
  assert_true(first != second)
  assert_true(
    retrying.protocol().selection_activity() is @sync.SelectionActivity::Working,
  )
}

///|
test "selection retains an earlier failed refresh" {
  let account = test_account()
  let durable = received_replica()
  let revision = @source_repository.SavedRevision::parse(2.0) catch {
    _ => abort("valid revision")
  }
  let (protocol, discovery) = test_protocol(account).begin_discovery()
  let protocol = protocol.discovered(
      account,
      discovery.unwrap(),
      Some([
        @source_repository.RemoteEntry::Present(
          test_document().id(),
          revision,
          "Remote",
          test_change_time(0.0),
        ),
      ]),
    ).0
  guard protocol.advance(durable)
    is (reading, Some(@sync.Action::GetRemote(read))) else {
    fail("background read")
  }
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  let state = State(protocol=reading)
  let (selected, effect) = state.select(saved, test_document().id())
  assert_eq(effect, None)
  let failed = selected.protocol().remote_failed(durable, read) catch {
      _ => abort("active background read")
    }
  guard selected.with_protocol(failed).settle_replica(durable)
    is (_, Some(Network(@sync.GetRemote(open)))) else {
    fail("refresh retry")
  }
  assert_eq(open.account(), account)
  assert_eq(open.document_id(), test_document().id())
}

///|
test "selection rejects a refresh response older than the current catalog" {
  let account = test_account()
  let durable = received_replica()
  let revision = @source_repository.SavedRevision::parse(2.0) catch {
    _ => abort("valid revision")
  }
  let (protocol, discovery) = test_protocol(account).begin_discovery()
  let protocol = protocol.discovered(
      account,
      discovery.unwrap(),
      Some([
        @source_repository.RemoteEntry::Present(
          test_document().id(),
          revision,
          "Remote",
          test_change_time(0.0),
        ),
      ]),
    ).0
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  let state = State(protocol~)
  guard state.select(saved, test_document().id())
    is (opening, Some(Network(@sync.GetRemote(attempt)))) else {
    fail("selected refresh")
  }
  let stale = @source_repository.RemoteDocument::Present(
    @source_repository.SavedRevision::parse(1.0) catch {
      _ => abort("valid revision")
    },
    @source_repository.Content("durable", test_change_time(0.0)),
  )
  guard opening.receive_remote(durable, attempt, stale) is (failed, None) &&
    failed.activity(durable) is Retryable(retry) &&
    failed.retry_sync(saved, retry) is (reading, Network(GetRemote(next))) else {
    fail("an insufficient response must allow retry without an immediate GET")
  }
  assert_true(next != attempt)
  let current = @source_repository.RemoteDocument::Present(
    revision,
    @source_repository.Content("newer", test_change_time(1)),
  )
  let rejected = try reading.receive_remote(durable, attempt, current) catch {
    @sync.WorkError::StaleWork => true
  } noraise {
    _ => false
  }
  assert_true(rejected)
  assert_true(
    reading.receive_remote(durable, next, current).1 is Some(Persist(_)),
  )
}

///|
test "remote refresh response from an old account persists without new network work" {
  let durable = edited_received_write().replica()
  let revision = @source_repository.SavedRevision::parse(2.0)
  let (protocol, discovery) = test_protocol(durable.account()).begin_discovery()
  let protocol = protocol.discovered(
      durable.account(),
      discovery.unwrap(),
      Some([
        @source_repository.RemoteEntry::Present(
          durable.document_id(),
          revision,
          "Remote",
          test_change_time(0.0),
        ),
      ]),
    ).0
  guard protocol.advance(durable)
    is (protocol, Some(@sync.Action::GetRemote(read))) else {
    fail("refresh read")
  }
  let (protocol, lookup) = protocol.begin_lookup() catch {
    _ => abort("lookup available")
  }
  let other = @source_repository.AccountId::parse("other") catch {
    _ => abort("valid account")
  }
  let protocol = protocol.resolved(lookup, @sync.Resolved(other, "Other")).0
  let state = State(protocol~)
  let remote = @source_repository.RemoteDocument::Present(
    revision,
    @source_repository.Content("durable", test_change_time(0.0)),
  )
  let (state, effect) = state.receive_remote(durable, read, remote)
  guard effect is Some(Persist(attempt)) else { fail("old account write") }
  let (state, completion) = state.complete(attempt, Ok(()))
  guard completion is @replica_persistence.Completion::Current(write) else {
    fail("old account write committed")
  }
  assert_eq(write.replica().account(), durable.account())
  assert_eq(write.replica().baseline_revision(), 2.0)
  assert_eq(write.replica().document().unwrap().text(), "edited")
  assert_eq(state.settle_replica(write.replica()).1, None)
  let (protocol, lookup) = state.protocol().begin_lookup()
  let protocol = protocol.resolved(
      lookup,
      @sync.Resolved(durable.account(), "Writer"),
    ).0
  guard state.with_protocol(protocol).settle_replica(write.replica())
    is (_, Some(Network(@sync.Action::CreateOperation(next)))) else {
    fail("returning to the original account resumes network work")
  }
  assert_eq(next.account(), durable.account())
}

///|
test "replacing a selection starts only the new remote-only fetch" {
  let account = test_account()
  let durable = received_replica()
  let second = @source_repository.DocumentId::parse(
    "10000000-0000-4000-8000-000000000002",
  ) catch {
    _ => abort("valid document id")
  }
  let revision1 = @source_repository.SavedRevision::parse(1.0) catch {
    _ => abort("valid revision")
  }
  let revision2 = @source_repository.SavedRevision::parse(2.0) catch {
    _ => abort("valid revision")
  }
  let (protocol, discovery) = test_protocol(account).begin_discovery()
  let protocol = protocol.discovered(
      account,
      discovery.unwrap(),
      Some([
        @source_repository.RemoteEntry::Present(
          test_document().id(),
          revision1,
          "First",
          test_change_time(0.0),
        ),
        @source_repository.RemoteEntry::Present(
          second,
          revision1,
          "Second",
          test_change_time(0.0),
        ),
      ]),
    ).0
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  let (selected, effect) = State(protocol~).select(saved, test_document().id())
  assert_eq(effect, None)
  let (protocol, discovery) = selected.protocol().begin_discovery()
  let protocol = protocol.discovered(
      account,
      discovery.unwrap(),
      Some([
        @source_repository.RemoteEntry::Present(
          test_document().id(),
          revision2,
          "First",
          test_change_time(0.0),
        ),
        @source_repository.RemoteEntry::Present(
          second,
          revision1,
          "Second",
          test_change_time(0.0),
        ),
      ]),
    ).0
  guard selected.with_protocol(protocol).select(saved, second)
    is (_, Some(Network(@sync.OpenRemote(opened)))) else {
    fail("new selection")
  }
  assert_eq(opened.document_id(), second)
}

///|
test "account switch cannot release a selected GET for the previous account" {
  let account = test_account()
  let durable = test_replica()
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  let state = State(protocol=test_open_protocol(account))
  let (state, effect) = state.submit(edited_write())
  guard effect is Some(Persist(attempt)) else { fail("persistence effect") }
  let (state, selected) = state.select(saved, test_document().id())
  assert_eq(selected, None)
  let (protocol, lookup) = state.protocol().begin_lookup()
  let other = @source_repository.AccountId::parse("other") catch {
    _ => abort("valid other account")
  }
  let protocol = protocol.resolved(
      lookup,
      @sync.AccountResult::Resolved(other, "Other"),
    ).0
  let (state, _) = state.with_protocol(protocol).complete(attempt, Ok(()))
  assert_eq(state.settle_replica(attempt.write().replica()).1, None)
}

///|
test "account resume retries durability without also starting network work" {
  let account = test_account()
  let durable = test_replica()
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  let state = State(protocol=test_protocol(account))
  let (state, effect) = state.submit(edited_write())
  guard effect is Some(Persist(attempt)) else { fail("persistence effect") }
  let (state, _) = state.complete(
    attempt,
    Err(@source_repository.ReplicaFailure::StorageUnavailable),
  )
  assert_eq(
    state.settle_account(saved, account, retry_failed=false),
    (state, []),
  )
  let (state, effects) = state.settle_account(saved, account, retry_failed=true)
  guard effects is [Persist(_)] else { fail("durability retry only") }
  assert_true(
    state.status(account, test_document().id())
    is @replica_persistence.Status::Persisting,
  )
}

///|
test "account recovery and remote selection cannot retry a deletion behind the editor" {
  for durable in [test_replica(), received_replica()] {
    let account = durable.account()
    let saved = @source_repository.SavedDocuments::from_documents([])
      .unwrap()
      .apply_replica(durable)
    let state = State(protocol=test_open_protocol(account))
    let (state, effect) = state.delete_local(
      durable,
      durable.document().unwrap(),
    )
    guard effect is Some(Persist(attempt)) else { fail("deletion") }
    let (state, completion) = state.complete(
      attempt,
      Err(@source_repository.WriteFailed),
    )
    assert_true(completion is Failed(_, WriteFailed))
    assert_true(state.persistence().pending_writes().next() is None)
    for effect in state.settle_account(saved, account, retry_failed=true).1 {
      assert_false(effect is Persist(_))
    }
    assert_false(
      state.select(saved, durable.document_id()).1 is Some(Persist(_)),
    )
  }
}

///|
test "network retry is consumed against the authoritative durable replica" {
  let replica = sending_replica()
  let protocol = test_protocol(replica.account())
  guard protocol.advance(replica)
    is (delivering, Some(@sync.Action::Deliver(attempt, operation))) else {
    fail("delivery")
  }
  let retryable = delivering.delivery_failed(replica, attempt) catch {
    _ => abort("active delivery")
  }
  guard retryable.activity(replica) is @sync.Activity::Retryable(retry) else {
    fail("retry capability")
  }
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(replica)
  let state = State(protocol=retryable)
  guard state.retry_sync(saved, retry)
    is (retried, Effect::Network(@sync.Action::Deliver(_, resent))) else {
    fail("retry delivery")
  }
  assert_eq(resent.operation_id(), operation.operation_id())
  let expired = try retried.retry_sync(saved, retry) catch {
    ExpiredRetry => true
  } noraise {
    _ => false
  }
  assert_true(expired)
}

///|
test "selection does not block a network retry" {
  let replica = sending_replica()
  let protocol = test_open_protocol(replica.account())
  guard protocol.advance(replica)
    is (delivering, Some(@sync.Action::Deliver(attempt, original))) else {
    fail("delivery")
  }
  let failed = delivering.delivery_failed(replica, attempt) catch {
    _ => abort("active delivery")
  }
  guard failed.activity(replica) is @sync.Activity::Retryable(retry) else {
    fail("retry capability")
  }
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(replica)
  let state = State(protocol=failed)
  let (selected, effect) = state.select(saved, replica.document_id())
  guard effect is Some(Network(@sync.Deliver(_, operation))) else {
    fail("automatic delivery retry")
  }
  assert_eq(operation.operation_id(), original.operation_id())
  let expired = try selected.retry_sync(saved, retry) catch {
    ExpiredRetry => true
  } noraise {
    _ => false
  }
  assert_true(expired)
}

///|
test "save_local replaces obsolete failed text even when replacement also fails" {
  let durable = test_replica()
  let (state, effect) = State().submit(edited_write())
  guard effect is Some(Persist(old)) else { fail("first write") }
  let (state, _) = state.complete(old, Err(@source_repository.WriteFailed))
  guard state.status(durable.account(), durable.document_id())
    is @replica_persistence.Retryable(old_retry, _) else {
    fail("failed write")
  }
  let (state, effect) = state.save_local(
    durable,
    test_working(durable, "durable"),
  )
  guard effect is Some(Persist(replacement)) else { fail("replacement write") }
  let expired = try state.retry_save(old_retry) catch {
    ExpiredRetry => true
  } noraise {
    _ => false
  }
  assert_true(expired)
  let (state, completion) = state.complete(
    replacement,
    Err(@source_repository.WriteFailed),
  )
  guard completion is @replica_persistence.Retryable(_, retry, _) else {
    fail("replacement can retry")
  }
  let (state, effect) = state.retry_save(retry)
  guard effect is Persist(attempt) else { fail("local retry") }
  let (state, completion) = state.complete(attempt, Ok(()))
  guard completion is @replica_persistence.Current(write) else {
    fail("latest text committed")
  }
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
    .apply_replica_write(write)
  assert_eq(
    saved
    .replica(durable.account(), durable.document_id())
    .unwrap()
    .document()
    .unwrap()
    .text(),
    "durable",
  )
  assert_true(
    state.status(durable.account(), durable.document_id())
    is @replica_persistence.Current,
  )
}

///|
test "replacement edits preserve only operations that could have reached the server" {
  let prepared = sending_replica()
  let baseline = received_replica().document().unwrap()
  for committed in [false, true] {
    let durable = if committed {
      prepared
    } else {
      edited_received_write().replica()
    }
    let state = State(protocol=test_protocol(durable.account()))
    let write = if committed {
      guard test_edit(prepared, "intermediate") is Persist(write) else {
        fail("edit")
      }
      write
    } else {
      prepared.store()
    }
    guard state.submit(write) is (saving, Some(Persist(first))) else {
      fail("first write")
    }
    let (failed, _) = saving.complete(first, Err(StorageUnavailable))
    let snapshot = @source_repository.SavedDocuments::from_documents([])
      .unwrap()
      .apply_replica(durable)
    for
      replacement in [
        baseline,
        durable.document().unwrap(),
        test_working(durable, "replacement"),
      ] {
      guard failed.save_local(durable, replacement)
        is (retry, Some(Persist(next))) else {
        fail("replacement")
      }
      let reopened = snapshot.apply_replica_write(next.write())
      let (done, _) = retry.complete(next, Ok(()))
      let saved = reopened
        .replica(durable.account(), durable.document_id())
        .unwrap()
      assert_true(saved.generation() > durable.generation())
      assert_eq(saved.document(), Some(replacement))
      let action = done.settle_replica(saved).1
      if committed {
        guard action is Some(Network(Deliver(_, operation))) else {
          fail("uncertain operation must survive")
        }
        assert_eq(
          @source_repository.ReplicaDirective::Send(operation),
          prepared.directive(),
        )
      } else if replacement == baseline {
        assert_eq(action, None)
      } else {
        assert_true(action is Some(Network(CreateOperation(_))))
      }
    }
  }
}

///|
test "retiring a preparation survives its commit even without a text change" {
  let durable = edited_received_write().replica()
  let prepared = sending_replica()
  guard State().submit(prepared.store()) is (saving, Some(Persist(first))) else {
    fail("preparation")
  }
  let (queued, _) = saving.delete_local(durable, durable.document().unwrap())
  guard queued.complete(first, Ok(())) is (deleting, Superseded(_, next)) else {
    fail("queued delete")
  }
  let (failed, _) = deleting.complete(next, Err(StorageUnavailable))
  guard failed.retry_document(durable.account(), durable.document_id())
    is (_, Some(Persist(restore))) else {
    fail("restore")
  }
  let live = restore.write().replica()
  assert_true(live.generation() > prepared.generation())
  assert_eq(live.document(), durable.document())
  assert_true(live.directive() is CreateOperation(_))
}

///|
test "undo queued before preparation completes cannot send the superseded text" {
  let durable = edited_received_write().replica()
  let original = received_replica().document().unwrap()
  let state = State(protocol=test_protocol(durable.account()))
  guard state.submit(sending_replica().store())
    is (saving, Some(Persist(first))) else {
    fail("preparation")
  }
  let (queued, effect) = saving.save_local(durable, original)
  assert_eq(effect, None)
  for
    outcome in [
      Ok(()),
      Err(@source_repository.ReplicaFailure::StorageUnavailable),
    ] {
    let (state, result) = queued.complete(first, outcome)
    let snapshot = @source_repository.SavedDocuments::from_documents([])
      .unwrap()
      .apply_replica(durable)
    let (storing, next, snapshot) = match result {
      Superseded(stored, next) =>
        (state, next, snapshot.apply_replica_write(stored))
      Retryable(_, retry, _) => {
        guard state.retry_save(retry) is (storing, Persist(next)) else {
          fail("retry")
        }
        (storing, next, snapshot)
      }
      _ => fail("undo must survive both preparation outcomes")
    }
    let reopened = snapshot.apply_replica_write(next.write())
    guard storing.complete(next, Ok(())) is (done, Current(write)) else {
      fail("undo commit")
    }
    assert_eq(
      reopened
      .replica(durable.account(), durable.document_id())
      .unwrap()
      .document(),
      Some(original),
    )
    assert_eq(done.settle_replica(write.replica()).1, None)
  }
}

///|
test "save_local retries matching failed acknowledgment without losing its baseline" {
  let durable = sending_replica()
  guard durable.directive() is @source_repository.Send(operation) else {
    fail("pending delivery")
  }
  let revision = @source_repository.SavedRevision::parse(2.0)
  let acknowledged = durable.acknowledge(operation.operation_id(), revision)
  let (state, effect) = State().submit(acknowledged)
  guard effect is Some(Persist(attempt)) else { fail("receipt write") }
  let (state, _) = state.complete(attempt, Err(@source_repository.WriteFailed))
  guard state.save_local(durable, test_working(durable, "after receipt"))
    is (_, Some(Persist(changed))) else {
    fail("replacement write")
  }
  assert_eq(changed.write().replica().baseline_revision(), 2.0)
  assert_true(
    changed.write().replica().directive()
    is @source_repository.CreateOperation(_),
  )
  let (state, effect) = state.save_local(
    durable,
    test_working(durable, "edited"),
  )
  guard effect is Some(Persist(retry)) else { fail("receipt retry") }
  let (_, completion) = state.complete(retry, Ok(()))
  guard completion is @replica_persistence.Current(write) else {
    fail("receipt committed")
  }
  assert_eq(write.replica().baseline_revision(), 2.0)
  assert_eq(write.replica().directive(), @source_repository.Synchronized)
  assert_eq(write.replica().document().unwrap().text(), "edited")
}

///|
test "save_local returning to durable text queues behind an in-flight edit" {
  let durable = test_replica()
  let (state, effect) = State().submit(edited_write())
  guard effect is Some(Persist(first)) else { fail("first write") }
  let (state, effect) = state.save_local(
    durable,
    test_working(durable, "durable"),
  )
  assert_eq(effect, None)
  let (state, completion) = state.complete(first, Ok(()))
  guard completion is @replica_persistence.Superseded(older, next) else {
    fail("return to durable text remains queued")
  }
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
    .apply_replica_write(older)
  let (_, completion) = state.complete(next, Ok(()))
  guard completion is @replica_persistence.Current(write) else {
    fail("latest text committed after older write")
  }
  assert_eq(
    saved
    .apply_replica_write(write)
    .replica(durable.account(), durable.document_id())
    .unwrap()
    .document()
    .unwrap()
    .text(),
    "durable",
  )
}

///|
test "returning to committed text cancels a failed unpublished removal" {
  let durable = test_replica()
  let removal = durable.request_deletion()
  guard removal is Remove(_) else { fail("unpublished removal") }
  let (state, effect) = State().delete_local(durable, test_document())
  guard effect is Some(Persist(attempt)) else { fail("removal attempt") }
  let (state, _) = state.complete(attempt, Err(@source_repository.WriteFailed))
  let (_, effect) = state.save_local(durable, test_document())
  assert_eq(effect, None)
  assert_true(state.persistence().pending_writes().next() is None)
}

///|
test "save_local unchanged text does not replace a failed atomic recovery" {
  let replica = edited_received_write().replica()
  let revision = @source_repository.SavedRevision::parse(2.0)
  guard replica.reconcile(
      @source_repository.RemoteDocument::Present(
        revision,
        @source_repository.Content("remote", test_change_time(0.0)),
      ),
    )
    is @source_repository.ReconcilePlan::Persist(diverged) else {
    fail("divergence")
  }
  let durable = diverged.replica()
  let recovery_id = @source_repository.DocumentId::parse(
    "30000000-0000-4000-8000-000000000001",
  )
  let fork = durable.fork(recovery_id)
  let (state, effect) = State().submit(fork)
  guard effect is Some(Persist(attempt)) else { fail("atomic fork") }
  let (state, _) = state.complete(attempt, Err(@source_repository.WriteFailed))
  let (state, effect) = state.save_local(
    durable,
    test_working(durable, "edited"),
  )
  assert_eq(effect, None)
  let (state, effect) = state.retry_document(
    durable.account(),
    durable.document_id(),
  )
  guard effect is Some(Persist(retry)) else { fail("fork retry") }
  let (_, completion) = state.complete(retry, Ok(()))
  guard completion is @replica_persistence.Current(write) else {
    fail("atomic recovery committed")
  }
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
    .apply_replica_write(write)
  assert_eq(saved.find(recovery_id).unwrap().text(), "edited")
  assert_eq(
    saved
    .replica(durable.account(), durable.document_id())
    .unwrap()
    .document()
    .unwrap()
    .text(),
    "remote",
  )
}

///|
test "delivery receipt follows the newest queued edit without early network work" {
  let durable = sending_replica()
  guard test_protocol(durable.account()).advance(durable)
    is (protocol, Some(@sync.Action::Deliver(delivery, _))) else {
    fail("delivery")
  }
  guard test_edit(durable, "latest")
    is @source_repository.EditPlan::Persist(newer) else {
    fail("newer edit")
  }
  let (state, effect) = State(protocol~).submit(newer)
  guard effect is Some(Persist(first)) else { fail("first write") }
  let revision = @source_repository.SavedRevision::parse(2.0)
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  let invalid = @source_repository.SavedRevision::parse(3.0)
  let stale = try
    state.finish_delivery(saved, delivery, Acknowledged(invalid))
  catch {
    @sync.WorkError::StaleWork => true
  } noraise {
    _ => false
  }
  assert_true(stale)
  let (state, effect) = state.finish_delivery(
    saved,
    delivery,
    Acknowledged(revision),
  )
  assert_eq(effect, None)
  guard state.complete(first, Ok(()))
    is (state, @replica_persistence.Superseded(_, next)) else {
    fail("receipt waits behind newer edit")
  }
  let (state, completion) = state.complete(next, Ok(()))
  guard completion is @replica_persistence.Completion::Current(write) else {
    fail("receipt committed")
  }
  assert_eq(write.replica().baseline_revision(), 2.0)
  assert_eq(write.replica().document().unwrap().text(), "latest")
  assert_true(
    state.status(durable.account(), durable.document_id())
    is @replica_persistence.Status::Current,
  )
}

///|
test "delivery outcomes share the causal replica lane without equating their effects" {
  let durable = sending_replica()
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  guard test_protocol(durable.account()).advance(durable)
    is (delivering, Some(@sync.Action::Deliver(delivery, operation))) else {
    fail("delivery")
  }
  guard test_edit(durable, "newer")
    is @source_repository.EditPlan::Persist(newer) else {
    fail("newer edit")
  }
  let (busy, effect) = State(protocol=delivering).submit(newer)
  guard effect is Some(Persist(active)) else { fail("newer write") }

  let revision = @source_repository.SavedRevision::parse(2.0)
  let (receipt, effect) = busy.finish_delivery(
    saved,
    delivery,
    Acknowledged(revision),
  )
  assert_eq(effect, None)
  guard receipt.complete(active, Ok(()))
    is (receipt, @replica_persistence.Superseded(_, next)) else {
    fail("receipt must wait for newer local text")
  }
  guard receipt.complete(next, Ok(()))
    is (_, @replica_persistence.Completion::Current(write)) &&
    write.replica().baseline_revision() == 2.0 &&
    write.replica().document().unwrap().text() == "newer" else {
    fail("receipt and newer text commit together")
  }

  let (conflicted, effect) = busy.finish_delivery(
    saved,
    delivery,
    RevisionConflict,
  )
  assert_eq(effect, None)
  guard conflicted.complete(active, Ok(()))
    is (conflicted, @replica_persistence.Completion::Current(write)) else {
    fail("newer edit commits")
  }
  guard conflicted.settle_replica(write.replica()).1
    is Some(Network(@sync.GetRemote(_))) else {
    fail("conflict fetch begins only after local commit")
  }

  let (uncertain, effect) = State(protocol=delivering).finish_delivery(
    saved,
    delivery,
    Unavailable,
  )
  assert_eq(effect, None)
  guard uncertain.protocol().activity(durable)
    is @sync.Activity::Retryable(retry) else {
    fail("uncertain response remains retryable")
  }
  let (unchanged, effect) = uncertain.save_local(
    durable,
    durable.document().unwrap(),
  )
  assert_eq(effect, None)
  assert_eq(unchanged, uncertain)
  guard uncertain.retry_sync(saved, retry)
    is (_, Network(@sync.Deliver(_, resent))) &&
    resent.operation_id() == operation.operation_id() else {
    fail("retry must resend the same operation")
  }
}

///|
test "failed deletion preserves live text and delivery facts in every receipt order" {
  let durable = sending_replica()
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  let account = durable.account()
  let id = durable.document_id()
  guard test_protocol(account).advance(durable)
    is (protocol, Some(Deliver(delivery, operation))) else {
    fail("delivery")
  }
  guard State(protocol~).save_local(durable, test_working(durable, "first"))
    is (saving, Some(Persist(first))) else {
    fail("initial save")
  }
  let latest = test_working(durable, "latest")
  let revision = @source_repository.SavedRevision::parse(2)
  for admitted in [false, true] {
    let expected = if admitted {
      latest
    } else {
      test_working(durable, "first")
    }
    for
      outcome in [
        DeliveryResult::Acknowledged(revision),
        OperationRejected,
        DocumentTooLarge,
        Unavailable,
      ] {
      // The receipt can precede deletion, follow its admission, or arrive
      // after the first write commits. Either pending transaction can fail.
      for commit_first in [false, true] {
        let last = if commit_first { 2 } else { 1 }
        for position in 0..<=last {
          let mut state = saving
          let mut snapshot = saved
          let mut active = first
          for step in 0..<=last {
            if position == step {
              let (next, effect) = state.finish_delivery(
                snapshot, delivery, outcome,
              )
              assert_eq(effect, None)
              state = next
            }
            if step == 0 {
              if admitted {
                let (next, effect) = state.save_local(durable, latest)
                assert_eq(effect, None)
                state = next
              }
              let (next, effect) = state.delete_local(durable, latest)
              assert_eq(effect, None)
              state = next
            } else if step == 1 && commit_first {
              guard state.complete(first, Ok(()))
                is (next, Superseded(write, deletion)) else {
                fail("queued deletion")
              }
              snapshot = snapshot.apply_replica_write(write)
              state = next
              active = deletion
            }
          }
          guard state.complete(active, Err(StorageUnavailable))
            is (failed, Failed(_, StorageUnavailable)) else {
            fail("deletion failure")
          }
          if !admitted && commit_first && outcome is Unavailable {
            let stored = snapshot.replica(account, id).unwrap()
            assert_eq(stored.document(), Some(expected))
            assert_eq(stored.baseline_revision(), 1.0)
            guard failed.settle_account(snapshot, account, retry_failed=true)
              is (_, [Network(Deliver(_, retried))]) else {
              fail("already stored")
            }
            assert_eq(retried, operation)
            continue
          }
          guard failed.settle_account(snapshot, account, retry_failed=true)
            is (restoring, [Persist(retry)]) else {
            fail("retry live write")
          }
          assert_eq(
            restoring.settle_replica(snapshot.replica(account, id).unwrap()).1,
            None,
          )
          guard restoring.complete(retry, Ok(())) is (done, Current(write)) else {
            fail("restore")
          }
          let reopened = snapshot
            .apply_replica_write(write)
            .replica(account, id)
            .unwrap()
          assert_eq(reopened.document(), Some(expected))
          assert_eq(
            reopened.baseline_revision(),
            if outcome is Acknowledged(_) {
              2.0
            } else {
              1.0
            },
          )
          let effect = done.settle_replica(reopened).1
          if outcome is Unavailable {
            guard effect is Some(Network(Deliver(_, retried))) else {
              fail("uncertain delivery")
            }
            assert_eq(retried, operation)
          } else {
            assert_true(effect is Some(Network(CreateOperation(_))))
          }
        }
      }
    }
  }
}

///|
test "a conflict retries a read behind the baseline without repeating delivery" {
  let durable = sending_replica()
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  guard test_protocol(durable.account()).advance(durable)
    is (delivering, Some(@sync.Action::Deliver(delivery, _))) else {
    fail("delivery")
  }
  guard State(protocol=delivering).finish_delivery(
      saved,
      delivery,
      RevisionConflict,
    )
    is (state, Some(Network(GetRemote(read)))) else {
    fail("conflict read")
  }
  let stale = try state.finish_delivery(saved, delivery, AccountChanged) catch {
    @sync.WorkError::StaleWork => true
  } noraise {
    _ => false
  }
  assert_true(stale)
  let old = @source_repository.RemoteDocument::Present(
    @source_repository.SavedRevision::parse(1),
    test_document().content(),
  )
  guard state.receive_remote(durable, read, old) is (failed, None) &&
    failed.activity(durable) is Retryable(retry) &&
    failed.retry_sync(saved, retry) is (reading, Network(GetRemote(next))) else {
    fail("retry conflict read")
  }
  let newer = @source_repository.RemoteDocument::Present(
    @source_repository.SavedRevision::parse(2),
    @source_repository.Content("remote", test_change_time(2)),
  )
  guard reading.receive_remote(durable, next, newer)
    is (_, Some(Persist(write))) else {
    fail("resolve conflict")
  }
  assert_true(write.write().replica().directive() is RecoveryRequired)
}

///|
test "422 replaces the DELETE id without reviving clean or edited text" {
  let first = @source_repository.OperationId::parse(
    "20000000-0000-4000-8000-000000000001",
  )
  let second = @source_repository.OperationId::parse(
    "20000000-0000-4000-8000-000000000002",
  )
  for live in [received_replica(), edited_received_write().replica()] {
    guard live.request_deletion().replica().directive()
      is CreateOperation(draft) else {
      fail("delete draft")
    }
    let durable = draft.start(first).replica()
    let saved = @source_repository.SavedDocuments::from_documents([])
      .unwrap()
      .apply_replica(durable)
    guard test_protocol(durable.account()).advance(durable)
      is (protocol, Some(Deliver(delivery, _))) else {
      fail("delete")
    }
    let state = State(protocol~)
    guard state.finish_delivery(saved, delivery, OperationRejected)
      is (saving, Some(Persist(write))) else {
      fail("retire id")
    }
    let (done, _) = saving.complete(write, Ok(()))
    let deleting = write.write().replica()
    assert_true(deleting.is_deleting())
    guard done.settle_replica(deleting)
      is (preparing, Some(Network(CreateOperation(attempt)))) else {
      fail("new id")
    }
    let (_, replacement) = preparing
      .protocol()
      .prepared(attempt, deleting, second)
    guard replacement.replica().directive() is Send(operation) else {
      fail("pending delete")
    }
    assert_eq(operation.operation_id(), second)
    assert_eq(operation.content(), @source_repository.PendingContent::Delete)
    assert_eq(operation.base_revision(), live.baseline_revision())
    guard state.finish_delivery(saved, delivery, DocumentTooLarge)
      is (failed, None) &&
      failed.activity(durable) is Retryable(retry) &&
      failed.retry_sync(saved, retry) is (_, Network(Deliver(_, original))) else {
      fail("unexpected 413 must not loop")
    }
    assert_eq(original.operation_id(), first)
  }
}

///|
test "413 blocks unchanged payload but 422 retires it without blocking" {
  let durable = sending_replica()
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  guard test_protocol(durable.account()).advance(durable)
    is (delivering, Some(@sync.Action::Deliver(delivery, _))) else {
    fail("delivery")
  }
  let (blocked, effect) = State(protocol=delivering).finish_delivery(
    saved,
    delivery,
    DocumentTooLarge,
  )
  guard effect is Some(Persist(write)) else {
    fail("retire oversized operation")
  }
  assert_true(
    blocked.protocol().activity(write.write().replica())
    is @sync.Activity::Blocked,
  )

  let (rejected, effect) = State(protocol=delivering).finish_delivery(
    saved,
    delivery,
    OperationRejected,
  )
  guard effect is Some(Persist(write)) else { fail("retire invalid operation") }
  assert_true(
    !(rejected.protocol().activity(write.write().replica())
    is @sync.Activity::Blocked),
  )
}

///|
fn blocked_replica() -> (
  State,
  @source_repository.SavedDocuments,
  @source_repository.DocumentReplica,
) raise {
  let durable = sending_replica()
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  guard test_protocol(durable.account()).advance(durable)
    is (protocol, Some(Deliver(delivery, _))) else {
    fail("delivery")
  }
  guard State(protocol~).finish_delivery(saved, delivery, DocumentTooLarge)
    is (saving, Some(Persist(attempt))) else {
    fail("reject")
  }
  let (blocked, _) = saving.complete(attempt, Ok(()))
  (
    blocked,
    saved.apply_replica_write(attempt.write()),
    attempt.write().replica(),
  )
}

///|
test "413 allows a newer remote revision to open and a failed refresh to retry" {
  let (blocked, saved, live) = blocked_replica()
  let account = live.account()
  let revision = @source_repository.SavedRevision::parse(2)
  let (protocol, discovery) = blocked.protocol().begin_discovery()
  let entry = @source_repository.RemoteEntry::Present(
    live.document_id(),
    revision,
    "remote",
    test_change_time(9),
  )
  let (protocol, _) = protocol.discovered(
    account,
    discovery.unwrap(),
    Some([entry]),
  )
  guard blocked.with_protocol(protocol).select(saved, live.document_id())
    is (reading, Some(Network(GetRemote(read)))) else {
    fail("refresh despite 413")
  }
  assert_true(reading.activity(live) is Working)
  let other_id = @source_repository.DocumentId::parse(
    "10000000-0000-4000-8000-000000000002",
  )
  let other = @source_repository.DocumentReplica::receive(
    account,
    @source_repository.Document::create(other_id, "other", test_change_time(0)),
    revision,
  )
  let (reading, _) = reading.settle_replica(other)
  assert_true(reading.protocol().has_selection())
  let failed = reading.with_protocol(
    reading.protocol().remote_failed(live, read),
  )
  guard failed.activity(live) is Retryable(retry) &&
    failed.retry_sync(saved, retry) is (reading, Network(GetRemote(next))) else {
    fail("retry read")
  }
  let remote = @source_repository.RemoteDocument::Present(
    revision,
    @source_repository.Content("durable", test_change_time(9)),
  )
  guard reading.receive_remote(live, next, remote)
    is (saving, Some(Persist(attempt))) else {
    fail("persist baseline")
  }
  let (done, _) = saving.complete(attempt, Ok(()))
  let updated = attempt.write().replica()
  assert_eq(updated.baseline_revision(), 2.0)
  assert_eq(updated.document(), live.document())
  let (ready, effect) = done.settle_replica(updated)
  assert_eq(effect, None)
  assert_true(ready.activity(updated) is Blocked)
  assert_true(
    ready.take_selection(saved.apply_replica_write(attempt.write()))
    is (_, Some(_), None),
  )
}

///|
test "413 survives Undo behind a smaller edit whether that edit commits or fails" {
  let (blocked, _, live) = blocked_replica()
  guard blocked.save_local(live, test_working(live, "smaller"))
    is (saving, Some(Persist(edit))) else {
    fail("edit")
  }
  let (undo, _) = saving.save_local(live, live.document().unwrap())
  for
    result in [
      Ok(()),
      Err(@source_repository.ReplicaFailure::StorageUnavailable),
    ] {
    let (state, completion) = undo.complete(edit, result)
    let (saving, active) = match completion {
      Superseded(_, next) => (state, next)
      Retryable(_, retry, _) => {
        guard state.retry_save(retry) is (saving, Persist(next)) else {
          fail("retry")
        }
        (saving, next)
      }
      _ => fail("queued Undo")
    }
    let (done, _) = saving.complete(active, Ok(()))
    assert_eq(active.write().replica().document(), live.document())
    assert_eq(done.settle_replica(active.write().replica()).1, None)
  }
}

///|
test "413 before or during a failed deletion blocks only the rejected text" {
  let durable = sending_replica()
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  guard test_protocol(durable.account()).advance(durable)
    is (protocol, Some(Deliver(delivery, _))) else {
    fail("delivery")
  }
  let state = State(protocol~)
  let draft = test_working(durable, "not admitted")
  guard state.delete_local(durable, draft) is (deleting, Some(Persist(active))) else {
    fail("delete")
  }
  let (resolved, _) = deleting.finish_delivery(
    saved,
    delivery,
    DocumentTooLarge,
  )
  let (failed, _) = resolved.complete(active, Err(StorageUnavailable))
  guard failed.settle_account(saved, durable.account(), retry_failed=true)
    is (saving, [Persist(retry)]) else {
    fail("restore")
  }
  let (restored, _) = saving.complete(retry, Ok(()))
  let live = retry.write().replica()
  assert_eq(live.document(), durable.document())
  assert_true(restored.activity(live) is Blocked)
  assert_eq(restored.settle_replica(live).1, None)

  guard state.finish_delivery(saved, delivery, DocumentTooLarge)
    is (saving, Some(Persist(reject))) else {
    fail("reject")
  }
  let (blocked, _) = saving.complete(reject, Ok(()))
  let live = reject.write().replica()
  guard blocked.delete_local(live, live.document().unwrap())
    is (deleting, Some(Persist(active))) else {
    fail("delete")
  }
  let (failed, _) = deleting.complete(active, Err(StorageUnavailable))
  assert_true(failed.activity(live) is Blocked)
  assert_eq(failed.save_local(live, live.document().unwrap()).1, None)
  let same_text = @source_repository.Document::create(
    live.document_id(),
    live.document().unwrap().text(),
    test_change_time(10),
  )
  guard failed.save_local(live, same_text) is (saving, Some(Persist(timestamp))) else {
    fail("store newer timestamp")
  }
  let (done, _) = saving.complete(timestamp, Ok(()))
  assert_true(done.activity(timestamp.write().replica()) is Blocked)
  guard failed.save_local(live, test_working(live, "smaller"))
    is (saving, Some(Persist(edit))) else {
    fail("edit")
  }
  let (done, _) = saving.complete(edit, Ok(()))
  assert_true(
    done.settle_replica(edit.write().replica()).1
    is Some(Network(CreateOperation(_))),
  )
}

///|
test "committed removal releases the block on an unpublished replica" {
  let original = test_replica()
  guard original.directive() is CreateOperation(draft) else {
    fail("unpublished")
  }
  let id = @source_repository.OperationId::parse(
    "20000000-0000-4000-8000-000000000001",
  )
  let durable = draft.start(id).replica()
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  guard test_protocol(durable.account()).advance(durable)
    is (protocol, Some(Deliver(delivery, _))) else {
    fail("delivery")
  }
  guard State(protocol~).finish_delivery(saved, delivery, DocumentTooLarge)
    is (saving, Some(Persist(reject))) else {
    fail("reject")
  }
  let (blocked, _) = saving.complete(reject, Ok(()))
  let live = reject.write().replica()
  assert_true(blocked.activity(live) is Blocked)
  guard blocked.delete_local(live, live.document().unwrap())
    is (deleting, Some(Persist(active))) else {
    fail("delete")
  }
  guard deleting.complete(active, Ok(())) is (removed, Current(Remove(_))) else {
    fail("remove")
  }
  assert_true(removed.activity(original) is Idle)
}

///|
test "413 retires an oversized operation without blocking newer text" {
  let durable = sending_replica()
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  guard test_protocol(durable.account()).advance(durable)
    is (delivering, Some(@sync.Action::Deliver(delivery, _))) else {
    fail("delivery")
  }
  guard test_edit(durable, "smaller")
    is @source_repository.EditPlan::Persist(newer) else {
    fail("newer text")
  }
  let (busy, effect) = State(protocol=delivering).submit(newer)
  guard effect is Some(Persist(active)) else { fail("write newer text") }
  let (retired, effect) = busy.finish_delivery(
    saved,
    delivery,
    DocumentTooLarge,
  )
  assert_eq(effect, None)
  guard retired.complete(active, Ok(()))
    is (retired, @replica_persistence.Superseded(_, next)) else {
    fail("retirement follows newer text")
  }
  guard retired.complete(next, Ok(()))
    is (retired, @replica_persistence.Completion::Current(write)) else {
    fail("retire operation")
  }
  assert_true(
    !(retired.protocol().activity(write.replica()) is @sync.Activity::Blocked),
  )
  assert_eq(write.replica().document().unwrap().text(), "smaller")
}

///|
test "account change preserves retry identity without starting another request" {
  let durable = sending_replica()
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  guard test_protocol(durable.account()).advance(durable)
    is (delivering, Some(@sync.Action::Deliver(delivery, operation))) else {
    fail("delivery")
  }
  let (changed, effect) = State(protocol=delivering).finish_delivery(
    saved,
    delivery,
    AccountChanged,
  )
  assert_eq(effect, None)
  guard changed.protocol().activity(durable) is @sync.Activity::Retryable(retry) else {
    fail("account change is retryable")
  }
  guard changed.retry_sync(saved, retry)
    is (_, Network(@sync.Deliver(_, resent))) &&
    resent.operation_id() == operation.operation_id() else {
    fail("same operation after account resolution")
  }
}

///|
test "remote refresh remains pending until its replica write commits" {
  let durable = received_replica()
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  let revision = @source_repository.SavedRevision::parse(2.0)
  let (protocol, discovery) = test_protocol(durable.account()).begin_discovery()
  let protocol = protocol.discovered(
      durable.account(),
      discovery.unwrap(),
      Some([
        @source_repository.RemoteEntry::Present(
          durable.document_id(),
          revision,
          "Remote",
          test_change_time(0.0),
        ),
      ]),
    ).0
  guard protocol.advance(durable)
    is (protocol, Some(@sync.Action::GetRemote(read))) else {
    fail("refresh read")
  }
  let state = State(protocol~)
  let remote = @source_repository.RemoteDocument::Present(
    revision,
    @source_repository.Content("remote", test_change_time(0.0)),
  )
  let (state, effect) = state.receive_remote(durable, read, remote)
  guard effect is Some(Persist(attempt)) else { fail("reconciled write") }
  assert_eq(attempt.write().replica().document().unwrap().text(), "durable")
  assert_eq(attempt.write().replica().remote_update().unwrap().remote(), remote)
  assert_eq(
    saved
    .replica(durable.account(), durable.document_id())
    .unwrap()
    .remote_update(),
    None,
  )
  assert_eq(state.settle_replica(durable).1, None)
  let (state, completion) = state.complete(attempt, Ok(()))
  guard completion is @replica_persistence.Completion::Current(write) else {
    fail("remote observation committed")
  }
  let committed = saved
    .apply_replica_write(write)
    .replica(durable.account(), durable.document_id())
    .unwrap()
  assert_eq(committed.document().unwrap().text(), "durable")
  assert_eq(committed.remote_update().unwrap().remote(), remote)
  assert_true(
    state.status(durable.account(), durable.document_id())
    is @replica_persistence.Status::Current,
  )
}

///|
test "remote refresh queues behind an in-flight edit without losing local text" {
  let durable = received_replica()
  let saved = @source_repository.SavedDocuments::from_documents([])
    .unwrap()
    .apply_replica(durable)
  let revision = @source_repository.SavedRevision::parse(2.0)
  let (protocol, discovery) = test_protocol(durable.account()).begin_discovery()
  let protocol = protocol.discovered(
      durable.account(),
      discovery.unwrap(),
      Some([
        @source_repository.RemoteEntry::Present(
          durable.document_id(),
          revision,
          "Remote",
          test_change_time(0.0),
        ),
      ]),
    ).0
  guard protocol.advance(durable)
    is (protocol, Some(@sync.Action::GetRemote(read))) else {
    fail("refresh read")
  }
  let (state, effect) = State(protocol~).save_local(
    durable,
    test_working(durable, "latest"),
  )
  guard effect is Some(Persist(first)) else { fail("local edit write") }
  let remote = @source_repository.RemoteDocument::Present(
    revision,
    @source_repository.Content("remote", test_change_time(0.0)),
  )
  let (state, effect) = state.receive_remote(durable, read, remote)
  assert_eq(effect, None)
  assert_eq(state.settle_replica(durable).1, None)
  guard state.complete(first, Ok(()))
    is (state, @replica_persistence.Superseded(older, next)) else {
    fail("remote observation waits behind local edit")
  }
  let saved = saved.apply_replica_write(older)
  assert_eq(next.write().replica().document().unwrap().text(), "latest")
  let (state, completion) = state.complete(next, Ok(()))
  guard completion is @replica_persistence.Completion::Current(write) else {
    fail("remote observation committed")
  }
  let saved = saved.apply_replica_write(write)
  let committed = saved
    .replica(durable.account(), durable.document_id())
    .unwrap()
  assert_eq(committed.document().unwrap().text(), "latest")
  assert_eq(committed.observed_revision(), 2.0)
  guard state.settle_replica(committed)
    is (state, Some(Network(@sync.Action::CreateRecovery(recovery)))) else {
    fail("durable divergence starts recovery")
  }
  let recovery_id = @source_repository.DocumentId::parse(
    "30000000-0000-4000-8000-000000000001",
  )
  let (protocol, fork) = state
    .protocol()
    .recover(committed, recovery, recovery_id)
  let (state, effect) = state.with_protocol(protocol).submit(fork)
  guard effect is Some(Persist(attempt)) else { fail("atomic recovery write") }
  let (_, completion) = state.complete(attempt, Ok(()))
  guard completion is @replica_persistence.Current(recovered) else {
    fail("atomic recovery committed")
  }
  let saved = saved.apply_replica_write(recovered)
  assert_eq(saved.find(recovery_id).unwrap().text(), "latest")
  assert_eq(
    saved
    .replica(durable.account(), durable.document_id())
    .unwrap()
    .document()
    .unwrap()
    .text(),
    "remote",
  )
}

///|
/// The replica's working document after the user types `text`.
fn test_working(
  replica : @source_repository.DocumentReplica,
  text : String,
) -> @source_repository.Document {
  match replica.document() {
    Some(document) => document.update(text, test_change_time(1.0))
    None =>
      @source_repository.Document::create(
        replica.document_id(),
        text,
        test_change_time(1.0),
      )
  }
}

///|
fn test_edit(
  replica : @source_repository.DocumentReplica,
  text : String,
) -> @source_repository.EditPlan {
  replica.edit(test_working(replica, text))
}

///|
fn test_change_time(value : Double) -> @source_repository.ChangeTime {
  @source_repository.ChangeTime::parse(value) catch {
    _ => abort("change time")
  }
}
