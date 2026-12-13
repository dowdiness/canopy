///|
#derive(Eq, Debug)
priv enum OpeningEvent {
  Start
  ChooseA
  ChooseB
  Body1
  Discover2
  Commit1
  Unavailable
  TooOld
  Retry
  LateFailure
  Body2
  Retain2
  Commit2
  SignOut
  StaleRetry
}

///|
priv enum OpeningEditor {
  Local
  A
  B
}

///|
priv enum OpeningEffect {
  Quiet
  Get
  Store
}

///|
// Recover opaque handles from the pure transitions, but check the command
// the app actually returns against Quint, independently of those handles.
fn replay_opening(
  trace : Array[
    (OpeningEvent, OpeningEditor, Double, Double, Int32, Bool, OpeningEffect),
  ],
  report~ : Bool = false,
) -> Unit raise {
  let account = sync_test_account("account")
  let id = document_id("remote")
  let key = @documents.Key::replica(account, id)
  let first = @source_repository.SavedRevision::parse(1)
  let second = @source_repository.SavedRevision::parse(2)
  let entry = @source_repository.RemoteEntry::Present(
    id,
    first,
    "first",
    test_change_time(0),
  )
  let body = @source_repository.RemoteDocument::Present(
    first,
    @source_repository.Content("first", test_change_time(0)),
  )
  let newer = @source_repository.RemoteDocument::Present(
    second,
    @source_repository.Content("second", test_change_time(1)),
  )
  let editing = {
    ..test_editing(),
    documents: @documents.Model(test_snapshot()).project_account(account),
  }
  let mut model = test_model(Editing(editing), discovered_sync(account, entry))
  let mut opening = None
  let mut write = None
  let mut read = None
  let mut previous = None
  let mut offered = None
  let checked = trace.mapi((i, row) => {
    let (event, editor, baseline, retained, rows, retryable, expected) = row
    let saved = model.page.saved_documents().unwrap()
    let mut effect : @replication.Effect? = None
    let msg : Msg? = match event {
      Start => None
      ChooseA => {
        effect = model.replication.select(saved, id).1
        Some(DocumentSelected(key))
      }
      ChooseB => Some(DocumentSelected(source_key("two")))
      SignOut => {
        let (sync, lookup) = model.sync().begin_lookup()
        model = model.with_sync(sync)
        Some(Sync(AccountResolved(lookup, SignedOut)))
      }
      StaleRetry => Some(RetrySelection(offered.unwrap()))
      Body1 => {
        let attempt = opening.unwrap()
        if model.sync().has_selection() {
          effect = model.replication.opened(saved, attempt, body).1
        }
        Some(Sync(OpenCompleted(attempt, Found(body))))
      }
      Discover2 => {
        let (sync, request) = model.sync().begin_discovery()
        model = model.with_sync(sync)
        Some(
          Sync(
            DiscoveryCompleted(
              account,
              request.unwrap(),
              Discovered([newer.entry(id).unwrap()]),
            ),
          ),
        )
      }
      Commit1 | Retain2 | Commit2 => {
        let attempt = write.unwrap()
        let (committed, _) = model.replication.complete(attempt, Ok(()))
        effect = committed.settle_replica(attempt.write().replica()).1
        write = None
        Some(Sync(ReplicaWriteCompleted(attempt, Ok(()))))
      }
      Unavailable if read is None =>
        Some(Sync(OpenCompleted(opening.unwrap(), Unavailable)))
      Unavailable => Some(Sync(RemoteCompleted(read.unwrap(), Unavailable)))
      TooOld => Some(Sync(RemoteCompleted(read.unwrap(), Found(body))))
      Retry => {
        guard selection_activity(model) is Retryable(action) else {
          fail("missing retry")
        }
        effect = Some(model.replication.retry_selection(saved, action).1)
        Some(RetrySelection(action))
      }
      LateFailure => Some(Sync(RemoteCompleted(previous.unwrap(), Unavailable)))
      Body2 => {
        let durable = saved.replica(account, id).unwrap()
        effect = model.replication.receive_remote(durable, read.unwrap(), newer).1
        Some(Sync(RemoteCompleted(read.unwrap(), Found(newer))))
      }
    }
    match effect {
      Some(Network(OpenRemote(attempt))) => {
        assert_true(opening != Some(attempt))
        opening = Some(attempt)
      }
      Some(Network(GetRemote(attempt))) => {
        assert_true(read != Some(attempt))
        previous = read
        read = Some(attempt)
      }
      Some(Persist(attempt)) => write = Some(attempt)
      None => ()
      _ => fail("unexpected network action")
    }
    assert_eq(msg is None, event is Start)
    if msg is Some(message) {
      let (next, cmd) = test_root_update(model, message)
      let commands = @debug.to_string(cmd)
      assert_eq(
        (i, event, commands.split("DocumentGet").count() - 1),
        (i, event, if expected is Get { 1 } else { 0 }),
      )
      // Only switching editors writes the local resume hint.
      let remember = event == ChooseB && !(trace[i - 1].1 is B)
      assert_eq(
        (i, event, commands.split("IndexedDBApply").count() - 1),
        (i, event, if expected is Store || remember { 1 } else { 0 }),
      )
      if event is (StaleRetry | LateFailure) {
        assert_eq(next.replication, model.replication)
      }
      if event is Retry {
        assert_eq(
          test_root_update(next, message).0.replication,
          next.replication,
        )
      }
      model = next
    }
    guard model.page is Editing(page) else { fail("lost editor") }
    let active = match editor {
      Local => source_key("one")
      A => key
      B => source_key("two")
    }
    let replica = page.documents.snapshot().replica(account, id)
    let count = listed_documents(model, page)
      .filter(row => row.1.docid() == key)
      .length()
    let retry = match selection_activity(model) {
      Retryable(action) => {
        offered = Some(action)
        true
      }
      _ => false
    }
    assert_eq(
      (
        (i, event),
        page.activation.key,
        replica.map_or(0.0, r => r.baseline_revision()),
        replica.map_or(0.0, r => r.observed_revision()),
        count,
        is_listed(model, page, key),
        retry,
      ),
      ((i, event), active, baseline, retained, rows, rows == 1, retryable),
    )
    if editor is A {
      assert_eq(
        page.documents.text(key),
        Some(if baseline == 1 { "first" } else { "second" }),
      )
    }
    event
  })
  if report {
    println("edge opening " + checked.map(e => @debug.to_string(e)).join(" "))
  }
}
