///|
#derive(Eq, Debug)
priv enum OpeningEvent {
  Start
  ChooseA
  ChooseB
  Body1
  Unavailable
  Retry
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
fn opening_base_model() -> (
  Model,
  AccountId,
  DocumentId,
  DocumentId,
  DocumentId,
) {
  let editor = test_editor()
  let emit = test_emit()
  let acct = test_account(1)
  let one = test_id(1)
  let two = test_id(2)
  let remote = test_id(99)
  let stored = navigation_stored(one, two)
  let (model, _) = initial_state(
    emit,
    false,
    NewDocument,
    Embedded,
    initial_hint=stored.1,
  )
  let (model, _) = update(
    model,
    Sync(@sync_store.Msg::from_response(Opened(Ok(stored.0)))),
    emit,
    editor,
  )
  let (model, _) = update(
    model,
    Sync(
      @sync_store.Msg::from_response(AccountResolved(Resolved(acct, "Writer"))),
    ),
    emit,
    editor,
  )
  let (model, _) = update(
    model,
    Sync(
      @sync_store.Msg::from_response(
        DiscoveryCompleted(
          acct,
          Discovered([
            Present(remote, test_rev(1.0), "first", test_time(0.0), path=None),
          ]),
        ),
      ),
    ),
    emit,
    editor,
  )
  (model, acct, one, two, remote)
}

///|
fn replay_opening(
  trace : Array[(OpeningEvent, OpeningEditor, Bool, Int32, Bool, OpeningEffect)],
  report~ : Bool = false,
) -> Unit raise {
  let editor = test_editor()
  let emit = test_emit()
  let (initial, acct, one, two, remote) = opening_base_model()
  let mut model = initial
  let mut opening : Int32? = None
  let checked = trace.mapi((i, row) => {
    let (event, expected_editor, stored, rows, retryable, expected_effect) = row
    let msg : Msg? = match event {
      Start => None
      ChooseA => Some(DocumentSelected(remote))
      ChooseB => Some(DocumentSelected(two))
      Body1 =>
        Some(
          Sync(
            @sync_store.Msg::from_response(
              RemoteFetched(
                acct,
                remote,
                Found(
                  Present(test_rev(1.0), "first", test_time(0.0), path=None),
                ),
                opening,
              ),
            ),
          ),
        )
      Unavailable =>
        Some(
          Sync(
            @sync_store.Msg::from_response(
              RemoteFetched(acct, remote, Unavailable, opening),
            ),
          ),
        )
      Retry | StaleRetry => Some(RetryOpen(remote))
      SignOut =>
        Some(Sync(@sync_store.Msg::from_response(AccountResolved(SignedOut))))
    }
    assert_eq(msg is None, event is Start)
    if msg is Some(message) {
      let (next, _cmd, log) = update_with_io(model, message, emit, editor)
      for effect in log {
        if effect is FetchRemote(_, _, generation) {
          opening = generation
        }
      }
      let get_count = log.filter(e => e is FetchRemote(_, _, _)).length()
      let put_count = log.filter(e => e is SaveDoc(_, _)).length()
      assert_eq(
        (i, event, get_count),
        (i, event, if expected_effect is Get { 1 } else { 0 }),
      )
      assert_eq(
        (i, event, put_count),
        (i, event, if expected_effect is Store { 1 } else { 0 }),
      )
      if event is StaleRetry {
        assert_eq(next.workspace, model.workspace)
      }
      let next = if event is Body1 &&
        next.workspace.remote_open() is Committing({ id: cid, .. }, rid) {
        let (committed, _) = update(
          next,
          Sync(@sync_store.Msg::from_response(DocSaved(rid, cid, true))),
          emit,
          editor,
        )
        committed
      } else {
        next
      }
      model = next
    }
    guard model.page is Editing(page) else { fail("lost editor") }
    let active = match expected_editor {
      Local => one
      A => remote
      B => two
    }
    let count = model.workspace
      .visible_docs()
      .filter(doc => doc.id == remote)
      .length()
    let retry = model.workspace.remote_open() is Failed(fid) && fid == remote
    assert_eq(
      (
        (i, event),
        page.id(),
        model.workspace.find(remote) is Some(_),
        count,
        model.workspace.is_listed(remote),
        retry,
      ),
      ((i, event), active, stored, rows, rows == 1, retryable),
    )
    if expected_editor is A {
      assert_eq(model.active_text(), "first")
    }
    event
  })
  if report {
    println("edge opening " + checked.map(e => @debug.to_string(e)).join(" "))
  }
}
