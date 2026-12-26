///|
fn app_test_ids() -> @sync_core.IdGen {
  let doc_seq = Ref(100)
  let op_seq = Ref(100)
  fn pad12(n : Int32) -> String {
    let raw = n.to_string()
    let buf = StringBuilder()
    for _ in 0..<(12 - raw.length()) {
      buf.write_char('0')
    }
    buf.write_string(raw)
    buf.to_string()
  }
  {
    document_id: () => {
      let n = doc_seq.val
      doc_seq.val = n + 1
      @sync_core.DocumentId::parse("10000000-0000-4000-8000-" + pad12(n)) catch {
        _ => abort("invalid test doc uuid")
      }
    },
    operation_id: () => {
      let n = op_seq.val
      op_seq.val = n + 1
      @sync_core.OperationId::parse("20000000-0000-4000-8000-" + pad12(n)) catch {
        _ => abort("invalid test op uuid")
      }
    },
  }
}

///|
fn test_id(n : Int32) -> DocumentId {
  let suffix = n.to_string().pad_start(12, '0')
  DocumentId::parse("11111111-1111-4111-8111-\{suffix}") catch {
    _ => abort("invalid test id")
  }
}

///|
/// The number of the list that is being read.
fn list_request(model : Model) -> Int32 {
  if model.workspace.catalog_status() is Loading(request) {
    request
  } else {
    0
  }
}

///|
fn test_account(n : Int32) -> @sync_core.AccountId {
  @sync_core.AccountId::parse("acct-\{n}") catch {
    _ => abort("invalid test account")
  }
}

///|
fn test_time(ms : Double) -> ChangeTime {
  ChangeTime::parse(ms) catch {
    _ => abort("invalid test time")
  }
}

///|
fn test_rev(r : Double) -> @sync_core.SavedRevision {
  @sync_core.SavedRevision::parse(r) catch {
    _ => abort("invalid test rev")
  }
}

///|
fn test_url(raw : String) -> @url.Url {
  @url.parse(raw) catch {
    _ => abort("invalid test url")
  }
}

///|
fn test_editor() -> MarkdownEditor {
  MarkdownEditor::MarkdownEditor(EDITOR_TEXT_ID)
}

///|
fn test_emit() -> Emit[Msg] {
  @cmd.Emit(_ => none)
}

///|
fn boot_empty(
  screen~ : Screen = Embedded,
  first_document~ : CreationIntent = NewDocument,
) -> Model {
  let editor = test_editor()
  let emit = test_emit()
  let (model, _) = initial_state(emit, false, first_document, screen)
  let (model, _) = update(
    model,
    Sync(@sync_store.Msg::from_response(Opened(Ok([])))),
    emit,
    editor,
    fresh_id=() => Some(test_id(1)),
    now=() => test_time(1000.0),
  )
  model
}

///|
test "startup with empty storage seeds welcome example when not embedded" {
  let model = boot_empty(
    screen=Browsing({ position: AtIndex, card_deletion: None, }),
    first_document=Example("# Welcome"),
  )
  assert_true(model.page is Editing(_))
  assert_eq(model.active_text(), "# Welcome")
  assert_true(active_save_state(model) is Some(Saving))
}

///|
fn device_record(
  id : DocumentId,
  text : String,
  changed_at : ChangeTime,
) -> @sync_core.Record {
  { id, text, changed_at, deleting: false, replica: None, }
}

///|
test "startup with storage unavailable enters recovery screen" {
  let editor = test_editor()
  let emit = test_emit()
  let (model, _) = initial_state(emit, false, NewDocument, Embedded)
  let (model, _) = update(
    model,
    Sync(@sync_store.Msg::from_response(Opened(Err(StorageUnavailable)))),
    emit,
    editor,
  )
  assert_true(model.page is Recovery(StorageUnavailable))
}

///|
test "editing, autosave, and save completion update the save state" {
  let editor = test_editor()
  let emit = test_emit()
  let model = boot_empty()
  assert_true(active_save_state(model) is None)
  let change = @editor.TextEdit::ReplaceAll("# Hello")
  let (model, _) = update(
    model,
    TextChanged(0, change, test_time(2000.0)),
    emit,
    editor,
  )
  assert_eq(model.active_text(), "# Hello")
  assert_true(active_save_state(model) is Some(Saving))
  let (model, _, io) = update_with_io(
    model,
    Sync(@sync_store.Msg::from_response(AutosaveElapsed(test_id(1), 2))),
    emit,
    editor,
  )
  guard io is [Write(_, Some(_))] else { abort("expected a local write") }
  let (model, _) = update(
    model,
    Sync(@sync_store.Msg::from_response(Written(test_id(1), true))),
    emit,
    editor,
  )
  assert_true(active_save_state(model) is Some(Saved))
}

///|
test "creating new document discards untouched ephemeral doc and switches" {
  let editor = test_editor()
  let emit = test_emit()
  let model = boot_empty()
  let (model, _) = update(
    model,
    CreateRequested,
    emit,
    editor,
    fresh_id=() => Some(test_id(2)),
    now=() => test_time(2000.0),
  )
  assert_eq(model.workspace.find(test_id(1)), None)
  assert_eq(model.workspace.find(test_id(2)), None)
  guard model.page is Editing(editing) else { abort("expected Editing") }
  assert_true(editing.target == Draft(test_id(2)))
  assert_eq(model.active_doc(), None)
}

///|
test "first edit promotes Draft target to Registered while preserving generation" {
  let editor = test_editor()
  let emit = test_emit()
  let model = boot_empty()
  guard model.page is Editing(before) else { abort("expected Editing") }
  assert_true(before.target == Draft(test_id(1)))
  let (model, _) = update(
    model,
    TextChanged(
      before.generation,
      @editor.TextEdit::ReplaceAll("hello"),
      test_time(2000.0),
    ),
    emit,
    editor,
  )
  guard model.page is Editing(after) else { abort("expected Editing") }
  assert_true(after.target == Registered(test_id(1)))
  assert_eq(after.generation, before.generation)
  assert_eq(model.active_text(), "hello")
}

///|
test "duplicate ID is rejected at Draft creation and on DiscoveryCompleted race" {
  let editor = test_editor()
  let emit = test_emit()
  let existing_id = test_id(1)
  let race_id = test_id(2)
  let acct = test_account(1)
  let model = boot_empty(first_document=Example("Existing body"))
  // 1. Duplicate local ID is rejected before mounting a Draft
  let (dup_local, _) = update(
    model,
    CreateRequested,
    emit,
    editor,
    fresh_id=() => Some(existing_id),
    now=() => test_time(2000.0),
  )
  guard dup_local.page is Editing(ed_local) else { abort("expected Editing") }
  assert_true(ed_local.target == Registered(existing_id))
  assert_eq(dup_local.active_text(), "Existing body")
  // 2. Runtime race: Draft(race_id) mounts while unused, then DiscoveryCompleted
  // introduces a remote-only doc with race_id before first edit
  let (signed_in, _) = update(
    model,
    Sync(
      @sync_store.Msg::from_response(
        AccountResolved(1, Resolved(acct, "Alice")),
      ),
    ),
    emit,
    editor,
  )
  let (drafted, _) = update(
    signed_in,
    CreateRequested,
    emit,
    editor,
    fresh_id=() => Some(race_id),
    now=() => test_time(2000.0),
  )
  let (raced, _) = update(
    drafted,
    Sync(
      @sync_store.Msg::from_response(
        DiscoveryCompleted(
          list_request(drafted),
          Discovered([
            Present(
              race_id,
              test_rev(1.0),
              "Remote body",
              test_time(1500.0),
              path=None,
            ),
          ]),
        ),
      ),
    ),
    emit,
    editor,
  )
  guard raced.page is Editing(before_race) else { abort("expected Editing") }
  assert_true(before_race.target == Draft(race_id))
  // 2a. When retry ID generation fails, Draft stays unpromoted and remote stays intact
  let (blocked, _) = update(
    raced,
    TextChanged(
      before_race.generation,
      @editor.TextEdit::ReplaceAll("Shadow"),
      test_time(2500.0),
    ),
    emit,
    editor,
    fresh_id=() => None,
  )
  guard blocked.page is Editing(ed_blocked) else { abort("expected Editing") }
  assert_true(ed_blocked.target == Draft(race_id))
  assert_eq(blocked.active_doc(), None)
  assert_true(blocked.workspace.is_remote_only(race_id))
  // 2b. When a fresh retry ID is available, Draft recovers with new ID, same generation, and updated URL
  let retry_id = test_id(3)
  let raced_writing = { ..raced, screen: Writing(AtDocument(race_id)), }
  let (recovered, cmd) = update(
    raced_writing,
    TextChanged(
      before_race.generation,
      @editor.TextEdit::ReplaceAll("Recovered text"),
      test_time(2500.0),
    ),
    emit,
    editor,
    fresh_id=() => Some(retry_id),
  )
  guard recovered.page is Editing(ed_recovered) else {
    abort("expected Editing")
  }
  assert_true(ed_recovered.target == Registered(retry_id))
  assert_eq(ed_recovered.generation, before_race.generation)
  assert_eq(recovered.active_text(), "Recovered text")
  assert_true(recovered.workspace.is_remote_only(race_id))
  assert_true(recovered.screen == Writing(AtDocument(retry_id)))
  assert_true(
    @debug.to_string(cmd).contains(
      @debug.to_string(@browser.replace_document(document_href(retry_id))),
    ),
  )
}

///|
test "deleting last document reconciles to a fresh empty document" {
  let editor = test_editor()
  let emit = test_emit()
  let model = boot_empty(first_document=Example("Note 1"))
  let (model, _) = update(model, DeleteRequested(test_id(1)), emit, editor)
  guard model.page is Editing(editing) else { abort("expected Editing") }
  assert_true(editing.delete_target == Some(test_id(1)))
  let (model, _) = update(
    model,
    DeleteConfirmed(test_id(1)),
    emit,
    editor,
    fresh_id=() => Some(test_id(2)),
    now=() => test_time(3000.0),
  )
  guard model.page is Editing(after) else { abort("expected Editing") }
  assert_true(after.target == Draft(test_id(2)))
  assert_eq(model.active_text(), "")
}

///|
test "editing is blocked while delete confirmation is active" {
  let editor = test_editor()
  let emit = test_emit()
  let model = boot_empty(first_document=Example("Original"))
  let (model, _) = update(model, DeleteRequested(test_id(1)), emit, editor)
  let (model, _) = update(
    model,
    TextChanged(0, @editor.TextEdit::ReplaceAll("Mutated"), test_time(2000.0)),
    emit,
    editor,
  )
  assert_eq(model.active_text(), "Original")
  let (model, _) = update(model, DeleteCancelled, emit, editor)
  guard model.page is Editing(after) else { abort("expected Editing") }
  assert_eq(after.delete_target, None)
}

///|
test "account resolution, discovery, and opening a remote-only document" {
  let editor = test_editor()
  let emit = test_emit()
  let acct = test_account(1)
  let remote_id = test_id(99)
  let model = boot_empty(
    screen=Browsing({ position: AtIndex, card_deletion: None, }),
  )
  let (model, _) = update(
    model,
    Sync(
      @sync_store.Msg::from_response(
        AccountResolved(1, Resolved(acct, "Alice")),
      ),
    ),
    emit,
    editor,
  )
  assert_true(
    model.workspace.session() is SignedIn(a, "Alice", ..) && a == acct,
  )
  let (model, _) = update(
    model,
    Sync(
      @sync_store.Msg::from_response(
        DiscoveryCompleted(
          list_request(model),
          Discovered([
            Present(
              remote_id,
              test_rev(1.0),
              "# Remote Doc",
              test_time(5000.0),
              path=None,
            ),
          ]),
        ),
      ),
    ),
    emit,
    editor,
  )
  assert_true(model.workspace.is_listed(remote_id))
  assert_true(model.workspace.is_remote_only(remote_id))
  let (model, _, io) = update_with_io(
    model,
    UrlChanged(test_url("https://loomark.test/#/d/\{remote_id}")),
    emit,
    editor,
  )
  guard io is [Read(_, _, request)] else { abort("expected a read") }
  assert_eq(model.opening, Some(remote_id))
  let (model, _) = update(
    model,
    Sync(
      @sync_store.Msg::from_response(
        ReadCompleted(
          remote_id,
          request,
          Found(
            Present(
              test_rev(1.0),
              "# Remote Doc\nFull body",
              test_time(5000.0),
              path=None,
            ),
          ),
        ),
      ),
    ),
    emit,
    editor,
  )
  // It is a document of this device now, and is shown while it is saved.
  assert_true(model.opening is None)
  assert_true(active_save_state(model) is Some(Saving))
  guard model.page is Editing(editing) else { abort("expected Editing") }
  assert_eq(editing.id(), remote_id)
  assert_eq(model.active_text(), "# Remote Doc\nFull body")
  assert_true(model.screen == Writing(AtDocument(remote_id)))
}

///|
test "routing to missing document redirects to index once signed out" {
  let editor = test_editor()
  let emit = test_emit()
  let missing_id = test_id(404)
  let model = boot_empty(
    screen=Browsing({ position: AtDocument(missing_id), card_deletion: None, }),
  )
  // The account may have the document.
  assert_true(
    model.screen ==
    Browsing({ position: AtDocument(missing_id), card_deletion: None, }),
  )
  // Once SignedOut, Missing resolves to AtIndex
  let (model, _) = update(
    model,
    Sync(@sync_store.Msg::from_response(AccountResolved(1, SignedOut))),
    emit,
    editor,
  )
  assert_true(
    model.screen == Browsing({ position: AtIndex, card_deletion: None, }),
  )
}

///|
test "routing stays on the link when account session is unavailable" {
  let editor = test_editor()
  let emit = test_emit()
  let target_id = test_id(503)
  let model = boot_empty(
    screen=Browsing({ position: AtDocument(target_id), card_deletion: None, }),
  )
  let (model, _) = update(
    model,
    Sync(@sync_store.Msg::from_response(AccountResolved(1, AccountUnavailable))),
    emit,
    editor,
  )
  assert_true(
    model.screen ==
    Browsing({ position: AtDocument(target_id), card_deletion: None, }),
  )
}

///|
test "remote open failure is shown and can be tried again" {
  let editor = test_editor()
  let emit = test_emit()
  let acct = test_account(1)
  let remote_id = test_id(77)
  let model = boot_empty(
    screen=Browsing({ position: AtIndex, card_deletion: None, }),
  )
  let (model, _) = update(
    model,
    Sync(
      @sync_store.Msg::from_response(
        AccountResolved(1, Resolved(acct, "Alice")),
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
            Present(
              remote_id,
              test_rev(1.0),
              "Title",
              test_time(5000.0),
              path=None,
            ),
          ]),
        ),
      ),
    ),
    emit,
    editor,
  )
  let (model, _, io) = update_with_io(
    model,
    UrlChanged(test_url("https://loomark.test/#/d/\{remote_id}")),
    emit,
    editor,
  )
  guard io is [Read(_, _, request)] else { abort("expected a read") }
  let (model, _) = update(
    model,
    Sync(
      @sync_store.Msg::from_response(
        ReadCompleted(remote_id, request, Unavailable),
      ),
    ),
    emit,
    editor,
  )
  assert_eq(model.failed_download(), Some(remote_id))
  // Clicking the failed card again reads it again.
  let (model, _) = update(model, DocumentSelected(remote_id), emit, editor)
  assert_eq(model.opening, Some(remote_id))
  assert_true(model.failed_download() is None)
}

///|
test "card deletion from index keeps user on Browsing screen and clears card_deletion" {
  let editor = test_editor()
  let emit = test_emit()
  let model = boot_empty(
    screen=Browsing({ position: AtIndex, card_deletion: None, }),
    first_document=Example("Card Note"),
  )
  let (model, _) = update(model, IndexDeleteRequested(test_id(1)), emit, editor)
  assert_true(
    model.screen ==
    Browsing({ position: AtIndex, card_deletion: Some(test_id(1)), }),
  )
  let (model, _) = update(model, DeleteCancelled, emit, editor)
  assert_true(
    model.screen == Browsing({ position: AtIndex, card_deletion: None, }),
  )
  // Now confirm deletion from card, once the document is stored
  let (model, _) = update(
    model,
    Sync(@sync_store.Msg::from_response(AutosaveElapsed(test_id(1), 2))),
    emit,
    editor,
  )
  let (model, _) = update(
    model,
    Sync(@sync_store.Msg::from_response(Written(test_id(1), true))),
    emit,
    editor,
  )
  let (model, _) = update(model, IndexDeleteRequested(test_id(1)), emit, editor)
  let (model, _) = update(
    model,
    DeleteConfirmed(test_id(1)),
    emit,
    editor,
    fresh_id=() => Some(test_id(2)),
    now=() => test_time(3000.0),
  )
  // While the removal is under way, card_deletion stays set on Browsing
  assert_true(
    model.screen ==
    Browsing({ position: AtIndex, card_deletion: Some(test_id(1)), }),
  )
  let (model, _) = update(
    model,
    Sync(@sync_store.Msg::from_response(Written(test_id(1), true))),
    emit,
    editor,
  )
  assert_true(
    model.screen == Browsing({ position: AtIndex, card_deletion: None, }),
  )
}

///|
test "returning to index via UrlChanged transitions Writing to Browsing" {
  let editor = test_editor()
  let emit = test_emit()
  let model = boot_empty(
    screen=Browsing({ position: AtIndex, card_deletion: None, }),
    first_document=Example("Hello"),
  )
  let (model, _) = update(
    model,
    UrlChanged(test_url("https://loomark.test/#/d/\{test_id(1)}")),
    emit,
    editor,
  )
  assert_true(model.screen == Writing(AtDocument(test_id(1))))
  let (model, _) = update(
    model,
    UrlChanged(test_url("https://loomark.test/#/")),
    emit,
    editor,
  )
  assert_true(
    model.screen == Browsing({ position: AtIndex, card_deletion: None, }),
  )
}

///|
test "sync lifecycle: link to account, deliver, and accept remote update" {
  let editor = test_editor()
  let emit = test_emit()
  let acct = test_account(1)
  let model = boot_empty(first_document=Example("Initial"))
  let (model, _) = update(
    model,
    Sync(
      @sync_store.Msg::from_response(
        AccountResolved(1, Resolved(acct, "Alice")),
      ),
    ),
    emit,
    editor,
  )
  let ids = app_test_ids()
  let (model, _, io) = update_with_io(
    model,
    StartSync(test_id(1)),
    emit,
    editor,
    ids~,
  )
  assert_eq(model.active_doc().bind(doc => doc.account()), Some(acct))
  guard io is [Write(_, Some(_))] else { abort("expected a local write") }
  let (model, _, io) = update_with_io(
    model,
    Sync(@sync_store.Msg::from_response(Written(test_id(1), true))),
    emit,
    editor,
    ids~,
  )
  guard io is [Send(_, _, _, request)] else {
    abort("expected delivery after durable save")
  }
  let (model, _, io) = update_with_io(
    model,
    Sync(
      @sync_store.Msg::from_response(
        SendCompleted(test_id(1), request, Acknowledged(test_rev(1.0))),
      ),
    ),
    emit,
    editor,
  )
  guard io is [Write(_, Some(_))] else { abort("expected a local write") }
  let (model, _) = update(
    model,
    Sync(@sync_store.Msg::from_response(Written(test_id(1), true))),
    emit,
    editor,
  )
  assert_true(
    model.active_doc() is Some(doc) && doc.sync_phase() is Some(Ready),
  )
  let entry : @sync_core.RemoteEntry = Present(
    test_id(1),
    test_rev(2.0),
    "Updated remotely",
    test_time(9000.0),
    path=None,
  )
  let (model, _, io) = update_with_io(
    model,
    Sync(
      @sync_store.Msg::from_response(
        DiscoveryCompleted(list_request(model), Discovered([entry])),
      ),
    ),
    emit,
    editor,
  )
  guard io is [Read(_, _, request)] else { abort("expected a read") }
  let (model, _) = update(
    model,
    Sync(
      @sync_store.Msg::from_response(
        ReadCompleted(
          test_id(1),
          request,
          Found(
            Present(
              test_rev(2.0),
              "Updated remotely",
              test_time(9000.0),
              path=None,
            ),
          ),
        ),
      ),
    ),
    emit,
    editor,
  )
  assert_true(
    model.active_doc() is Some(doc) && doc.sync_phase() is Some(UpdateAvailable),
  )
  let (model, _) = update(model, AcceptRemote(test_id(1)), emit, editor)
  assert_eq(model.active_text(), "Updated remotely")
}

///|
test "ViewportChanged updates compact flag across page states" {
  let editor = test_editor()
  let emit = test_emit()
  let (model, _) = initial_state(emit, false, NewDocument, Embedded)
  let (model, _) = update(model, ViewportChanged(500.0), emit, editor)
  assert_eq(model.compact, true)
  let (model, _) = update(model, ViewportChanged(1024.0), emit, editor)
  assert_eq(model.compact, false)
}

///|
test "focus mode toggle and escape handling" {
  let editor = test_editor()
  let emit = test_emit()
  let model = boot_empty()
  assert_eq(model.focus_mode, false)
  let (model, _) = update(model, FocusModeToggled, emit, editor)
  assert_eq(model.focus_mode, true)
  let (model, _) = update(model, EscapePressed, emit, editor)
  assert_eq(model.focus_mode, false)
}

///|
test "composition blocks document switching until ended" {
  let editor = test_editor()
  let emit = test_emit()
  let model = boot_empty(first_document=Example("First"))
  let (model, _) = update(model, CompositionStarted(0), emit, editor)
  guard model.page is Editing(editing) else { abort("expected Editing") }
  assert_eq(editing.can_activate(model.workspace), false)
  let (model, _) = update(model, CompositionEnded(0), emit, editor)
  guard model.page is Editing(after) else { abort("expected Editing") }
  assert_eq(after.can_activate(model.workspace), true)
}

///|
test "import markdown creates and activates new document" {
  let editor = test_editor()
  let emit = test_emit()
  let model = boot_empty()
  let bytes = @utf8.encode("# Imported\r\nLine 2")
  let (model, _) = update(
    { ..model, imports_pending: 1, },
    ImportReadCompleted(model.navigation_epoch, Ok(bytes)),
    emit,
    editor,
    fresh_id=() => Some(test_id(7)),
    now=() => test_time(4000.0),
  )
  assert_eq(model.imports_pending, 0)
  assert_eq(model.active_text(), "# Imported\nLine 2")
}

///|
test "index_route parses document URLs" {
  let id = test_id(3)
  let parsed = path => {
    index_route(@url.parse("https://example.com/#/d/" + path))
  }
  assert_true(parsed(id.value()) is Some(CardFromIndex(it)) && it == id)
  assert_true(parsed("source/36/\{id}") is None)
  assert_true(parsed("") is None)
}

///|
test "allocation failure enters OpeningNew on final deletion and RetryOpeningNewCreation recovers" {
  let emit = test_emit()
  let editor = test_editor()
  let (model, _) = initial_state(emit, false, NewDocument, Embedded)
  let existing = device_record(test_id(1), "Note 1", test_time(1000.0))
  let (model, _) = update(
    model,
    Sync(@sync_store.Msg::from_response(Opened(Ok([existing])))),
    emit,
    editor,
    fresh_id=() => Some(test_id(1)),
    now=() => test_time(1000.0),
  )
  let (model, _) = update(model, DeleteRequested(test_id(1)), emit, editor)
  let (model, _) = update(
    model,
    DeleteConfirmed(test_id(1)),
    emit,
    editor,
    fresh_id=() => None,
    now=() => test_time(2000.0),
  )
  assert_true(model.page is OpeningNew(_, _))
  let (model, _) = update(
    model,
    RetryOpeningNewCreation,
    emit,
    editor,
    fresh_id=() => Some(test_id(2)),
    now=() => test_time(3000.0),
  )
  assert_true(
    model.page is Editing({ target: Draft(id), .. }) && id == test_id(2),
  )
}

///|
test "a link to a document of another account goes to the index" {
  let session = Session77::start()
  session.visit(far)
  session.downloaded()
  session.answer(Written(far, true))
  session.visit(test_id(1))
  session.send(VisibilityChanged(false))
  session.switch_account()
  // The document of the other account is still on this device.
  assert_true(session.model.workspace.find(far) is Some(_))
  session.visit(far)
  assert_true(session.model.screen is Browsing({ position: AtIndex, .. }))
}

///|
test "LogoutCompleted keeps active replica mounted" {
  let editor = test_editor()
  let emit = test_emit()
  let acct = test_account(1)
  let replica_id = test_id(55)
  let replica_text = "# Synced replica"
  let replica = {
    ..device_record(replica_id, replica_text, test_time(1000.0)),
    replica: Some({
      account: acct,
      baseline: Present(test_rev(1.0), replica_text, test_time(1000.0)),
      pending: None,
    }),
  }
  let (model, _) = initial_state(emit, false, NewDocument, Embedded)
  let (model, _) = update(
    model,
    Sync(@sync_store.Msg::from_response(Opened(Ok([replica])))),
    emit,
    editor,
    fresh_id=() => Some(test_id(2)),
  )
  let (model, _) = update(
    model,
    Sync(
      @sync_store.Msg::from_response(
        AccountResolved(1, Resolved(acct, "Alice")),
      ),
    ),
    emit,
    editor,
  )
  let (model, _) = update(model, DocumentSelected(replica_id), emit, editor)
  guard model.page is Editing(before) else { abort("expected Editing") }
  assert_true(before.target == Registered(replica_id))
  assert_eq(model.active_text(), replica_text)
  let (model, _) = update(model, LogoutRequested, emit, editor)
  let (model, _) = update(
    model,
    Sync(@sync_store.Msg::from_response(LogoutCompleted(true))),
    emit,
    editor,
  )
  assert_true(model.workspace.session() is SignedOut)
  guard model.page is Editing(after) else { abort("expected Editing") }
  assert_true(after.target == Registered(replica_id))
  assert_eq(after.generation, before.generation)
  assert_eq(model.active_text(), replica_text)
}

///|
test "sidebar item for active doc stays Editing while browsing and selecting it enters editor" {
  let editor = test_editor()
  let emit = test_emit()
  let model = boot_empty(
    screen=Browsing({ position: AtIndex, card_deletion: None, }),
    first_document=Example("# First"),
  )
  guard model.page is Editing(editing) else { abort("expected Editing") }
  let rows = listed_rows(model, editing)
  assert_true(rows.length() == 1)
  let (_, seed) = rows[0]
  assert_true(seed.selection() is Editing)
  let href = document_href(editing.id())
  let (model, cmd) = update(model, DocumentSelected(editing.id()), emit, editor)
  assert_true(
    @debug.to_string(cmd).contains(
      @debug.to_string(@browser.push_document(href)),
    ),
  )
  let (model, _) = update(
    model,
    UrlChanged(test_url("https://loomark.test/" + href)),
    emit,
    editor,
  )
  assert_true(model.screen == Writing(AtDocument(editing.id())))
}

///|
test "selecting local doc from Browsing enters Writing synchronously before UrlChanged" {
  let editor = test_editor()
  let emit = test_emit()
  let model = boot_empty(
    screen=Browsing({ position: AtIndex, card_deletion: None, }),
    first_document=Example("# Synced"),
  )
  guard model.page is Editing(editing) else { abort("expected Editing") }
  let id = editing.id()
  let href = document_href(id)
  let (model, cmd) = update(model, DocumentSelected(id), emit, editor)
  // Screen must become Writing immediately (removing #loomark-editor inert) before UrlChanged arrives.
  assert_true(model.screen == Writing(AtDocument(id)))
  assert_true(
    @debug.to_string(cmd).contains(
      @debug.to_string(@browser.push_document(href)),
    ),
  )
  // Echoed UrlChanged from push_document is an idempotent no-op.
  let (after_url, url_cmd) = update(
    model,
    UrlChanged(test_url("https://loomark.test/" + href)),
    emit,
    editor,
  )
  assert_true(after_url.screen == Writing(AtDocument(id)))
  assert_false(@debug.to_string(url_cmd).contains("Nav"))
}

///|
test "a link to a document that nobody has goes to the index once the list says so" {
  let editor = test_editor()
  let emit = test_emit()
  let missing_id = test_id(99)
  let replica_id = test_id(1)
  let acct = test_account(1)
  let rep_text = "# Synced\n"
  let replica = {
    ..device_record(replica_id, rep_text, test_time(1000.0)),
    replica: Some({ account: acct, baseline: Missing, pending: None, }),
  }
  let screen = Screen::Browsing({
    position: AtDocument(missing_id),
    card_deletion: None,
  })
  let (model, _) = initial_state(emit, false, NewDocument, screen)
  let (model, _) = update(
    model,
    Sync(@sync_store.Msg::from_response(Opened(Ok([replica])))),
    emit,
    editor,
    fresh_id=() => Some(test_id(2)),
    now=() => test_time(2000.0),
  )
  assert_true(model.screen is Browsing({ position: AtDocument(_), .. }))
  let (model, _) = update(
    model,
    Sync(
      @sync_store.Msg::from_response(
        AccountResolved(1, Resolved(acct, "Account A")),
      ),
    ),
    emit,
    editor,
    ids=app_test_ids(),
  )
  assert_true(model.screen is Browsing({ position: AtDocument(_), .. }))
  let (model, _) = update(
    model,
    Sync(
      @sync_store.Msg::from_response(
        DiscoveryCompleted(list_request(model), Discovered([])),
      ),
    ),
    emit,
    editor,
  )
  assert_true(model.screen is Browsing({ position: AtIndex, .. }))
  let (model, _) = update(model, DocumentSelected(replica_id), emit, editor)
  assert_true(model.screen is Writing(AtDocument(id)) && id == replica_id)
  assert_eq(model.active_text(), "# Synced\n")
}

///|
fn update(
  model : Model,
  msg : Msg,
  emit : Emit[Msg],
  editor : MarkdownEditor,
  fresh_id~ : () -> DocumentId? = @sync_browser.fresh_document_id,
  now~ : () -> ChangeTime = @sync_browser.now_change_time,
  ids~ : @sync_core.IdGen = @sync_browser.browser_ids(),
) -> (Model, Cmd) {
  let (next, cmd, _io) = update_with_io(
    model,
    msg,
    emit,
    editor,
    fresh_id~,
    now~,
    ids~,
  )
  (next, cmd)
}

///|
/// The application with the documents 1 and 2 on this device and 77 only in the
/// cloud, signed in, with the index in front.
priv struct Session77 {
  mut model : Model
  mut read : Int32
  mut reads : Int32
  mut check : Int32
}

///|
let far : DocumentId = test_id(77)

///|
fn Session77::start() -> Session77 {
  let (model, _) = initial_state(
    test_emit(),
    false,
    NewDocument,
    Browsing({ position: AtIndex, card_deletion: None, }),
    initial_hint=Some(test_id(1)),
  )
  let session = { model, read: 0, reads: 0, check: 0, }
  let (records, _) = navigation_stored(test_id(1), test_id(2))
  session.answer(Opened(Ok(records)))
  session.sign_in()
  session
}

///|
fn Session77::send(self : Self, msg : Msg) -> Unit {
  let (model, _, io) = update_with_io(
    self.model,
    msg,
    test_emit(),
    test_editor(),
  )
  self.model = model
  for effect in io {
    match effect {
      Read(_, _, number) => {
        self.read = number
        self.reads += 1
      }
      ResolveAccount(number) => self.check = number
      _ => ()
    }
  }
}

///|
fn Session77::answer(self : Self, response : @sync_core.Response) -> Unit {
  self.send(Sync(@sync_store.Msg::from_response(response)))
}

///|
/// Answer the account check and the list.
fn Session77::sign_in(self : Self) -> Unit {
  let account = test_account(1)
  self.answer(AccountResolved(self.check, Resolved(account, "Alice")))
  let time = test_time(1.0)
  self.answer(
    DiscoveryCompleted(
      list_request(self.model),
      Discovered([Present(far, test_rev(1.0), "Title", time, path=None)]),
    ),
  )
}

///|
fn Session77::downloaded(self : Self) -> Unit {
  let time = test_time(1.0)
  let document = @sync_core.RemoteDocument::Present(
    test_rev(1.0),
    "# Far",
    time,
    path=None,
  )
  self.answer(ReadCompleted(far, self.read, Found(document)))
}

///|
fn Session77::visit(self : Self, id : DocumentId) -> Unit {
  self.send(UrlChanged(test_url("https://loomark.test/" + document_href(id))))
}

///|
/// The Editor is in front with this document, and the URL names it.
fn Session77::shows(self : Self, id : DocumentId) -> Bool {
  self.model.screen == Writing(AtDocument(id)) &&
  self.model.page is Editing(editing) &&
  editing.id() == id
}

///|
test "a document chosen beside the editor opens although the account is checked meanwhile" {
  let session = Session77::start()
  session.send(DocumentSelected(test_id(1)))
  // It is given up if nobody can say whether the document exists.
  session.send(DocumentSelected(far))
  session.send(VisibilityChanged(false))
  session.answer(AccountResolved(session.check, AccountUnavailable))
  assert_true(session.model.opening is None)
  session.send(VisibilityChanged(false))
  session.sign_in()
  assert_true(session.shows(test_id(1)))
  session.reads = 0
  session.send(DocumentSelected(far))
  // The editor and the URL stay with the first document until then.
  assert_true(session.shows(test_id(1)))
  session.send(VisibilityChanged(false))
  session.sign_in()
  session.downloaded()
  assert_true(session.shows(far))
  assert_eq(session.model.active_text(), "# Far")
  assert_eq(session.reads, 1)
}

///|
test "a document that arrives during a delete confirmation opens after it" {
  for asked in [test_id(1), test_id(2)] {
    let session = Session77::start()
    session.visit(far)
    session.send(IndexDeleteRequested(asked))
    session.downloaded()
    assert_true(
      session.model.screen is Browsing({ card_deletion: Some(_), .. }),
    )
    session.send(DeleteCancelled)
    assert_true(session.shows(far))
  }
}

///|
test "a link to a document that is being deleted waits for the end of it" {
  for ok in [true, false] {
    let session = Session77::start()
    session.send(IndexDeleteRequested(test_id(2)))
    session.send(DeleteConfirmed(test_id(2)))
    session.visit(test_id(2))
    session.answer(Written(test_id(2), ok))
    if ok {
      assert_true(session.model.screen is Browsing({ position: AtIndex, .. }))
    } else {
      assert_true(session.shows(test_id(2)))
    }
  }
}

///|
test "a link that cannot be read shows its card instead of another document" {
  let session = Session77::start()
  session.send(DocumentSelected(test_id(1)))
  session.visit(far)
  session.answer(ReadCompleted(far, session.read, Unavailable))
  assert_true(
    session.model.screen is Browsing({ position: AtDocument(id), .. }) &&
    id == far,
  )
  assert_eq(session.model.failed_download(), Some(far))
}

///|
/// Another account is signed in, which has no documents.
fn Session77::switch_account(self : Self) -> Unit {
  let bob = test_account(2)
  self.answer(AccountResolved(self.check, Resolved(bob, "Bob")))
  self.answer(DiscoveryCompleted(list_request(self.model), Discovered([])))
}

///|
test "the editor leaves a document of another account once somebody else signs in" {
  // The text arrives during the check, or was open before.
  for during in [true, false] {
    let session = Session77::start()
    session.visit(far)
    if !during {
      session.downloaded()
      assert_true(session.shows(far))
    }
    session.send(VisibilityChanged(false))
    if during {
      session.downloaded()
    }
    session.switch_account()
    assert_true(session.model.active_text() != "# Far")
  }
}

///|
test "a delete confirmation ends when its document disappears" {
  let session = Session77::start()
  session.visit(far)
  session.downloaded()
  session.visit(test_id(1))
  session.send(UrlChanged(test_url("https://loomark.test/#/")))
  session.send(IndexDeleteRequested(far))
  session.send(VisibilityChanged(false))
  session.switch_account()
  session.send(DocumentSelected(test_id(2)))
  assert_true(session.shows(test_id(2)))
}

///|
test "a link that says nothing ends the waiting for the one before" {
  let session = Session77::start()
  session.visit(far)
  session.send(
    UrlChanged(test_url("https://loomark.test/#/d/source/36/\{far}")),
  )
  session.downloaded()
  assert_false(session.shows(far))
}

///|
test "a link waits for a list that is being read again" {
  let session = Session77::start()
  session.send(VisibilityChanged(false))
  let new = test_id(91)
  session.visit(new)
  session.answer(
    AccountResolved(session.check, Resolved(test_account(1), "Alice")),
  )
  assert_eq(session.model.opening, Some(new))
}
