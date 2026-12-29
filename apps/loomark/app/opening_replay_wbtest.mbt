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
fn opening_base_model() -> (Model, DocumentId, DocumentId, DocumentId) {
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
    Embedded(None),
    initial_hint=stored.1,
  )
  let (model, _) = update(
    model,
    Sync(
      @sync_store.Msg::from_response(
        Opened(Some({ records: stored.0, unreadable: {}, })),
      ),
    ),
    emit,
    editor,
  )
  let (model, _) = update(
    model,
    Sync(
      @sync_store.Msg::from_response(
        AccountResolved(1, Resolved(acct, "Writer")),
      ),
    ),
    emit,
    editor,
  )
  let (model, _) = update(
    model,
    Sync(
      @sync_store.Msg::from_response(
        DiscoveryCompleted(
          list_request(model),
          Discovered([
            Present(remote, test_rev(1.0), "first", test_time(0.0), path=None),
          ]),
        ),
      ),
    ),
    emit,
    editor,
  )
  (model, one, two, remote)
}

///|
fn replay_opening(
  trace : Array[(OpeningEvent, OpeningEditor, Bool, Int32, Bool, OpeningEffect)],
  report~ : Bool = false,
) -> Unit raise {
  let editor = test_editor()
  let emit = test_emit()
  let (initial, one, two, remote) = opening_base_model()
  let mut model = initial
  let mut request : Int32 = 0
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
              ReadCompleted(
                remote,
                request,
                Found(
                  Present(test_rev(1.0), "first", test_time(0.0), path=None),
                ),
              ),
            ),
          ),
        )
      Unavailable =>
        Some(
          Sync(
            @sync_store.Msg::from_response(
              ReadCompleted(remote, request, Unavailable),
            ),
          ),
        )
      Retry | StaleRetry => Some(DownloadRequested(remote))
      SignOut =>
        Some(Sync(@sync_store.Msg::from_response(LogoutCompleted(true))))
    }
    assert_eq(msg is None, event is Start)
    if msg is Some(message) {
      if event is SignOut {
        model = update(model, LogoutRequested, emit, editor).0
      }
      let (next, _cmd, log) = update_with_io(model, message, emit, editor)
      for effect in log {
        if effect is Read(_, _, asked) {
          request = asked
        }
      }
      let get_count = log.filter(e => e is Read(_, _, _)).length()
      let put_count = log.filter(e => e is Write(_, ..)).length()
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
      let next = if event is Body1 {
        let (committed, _) = update(
          next,
          Sync(@sync_store.Msg::from_response(Written(remote, Done))),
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
    let retry = model.failed_download() == Some(remote)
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
