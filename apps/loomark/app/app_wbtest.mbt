///|
fn test_id(n : Int32) -> DocumentId {
  let suffix = n.to_string().pad_start(12, '0')
  DocumentId::parse("11111111-1111-4111-8111-\{suffix}") catch {
    _ => abort("invalid test id")
  }
}

///|
fn test_account(n : Int32) -> AccountId {
  AccountId::parse("acct-\{n}") catch {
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
fn test_rev(r : Double) -> @workspace.SavedRevision {
  @workspace.SavedRevision::parse(r) catch {
    _ => abort("invalid test rev")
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
    Opened(Ok({ docs: [], editing_hint: None, })),
    emit,
    editor,
    fresh_id=() => test_id(1),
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
  assert_true(document_durability(model) == Some(Saving))
}

///|
test "startup with storage unavailable enters recovery screen" {
  let editor = test_editor()
  let emit = test_emit()
  let (model, _) = initial_state(emit, false, NewDocument, Embedded)
  let (model, _) = update(model, Opened(Err(StorageUnavailable)), emit, editor)
  assert_true(model.page is Recovery(StorageUnavailable, false))
}

///|
test "editing, autosave, and save completion update durability" {
  let editor = test_editor()
  let emit = test_emit()
  let model = boot_empty()
  assert_true(document_durability(model) == Some(NotStarted))
  let change = @text_change.TextChange::ReplaceAll("# Hello")
  let (model, _) = update(
    model,
    TextChanged(0, change, test_time(2000.0)),
    emit,
    editor,
  )
  assert_eq(model.active_text(), "# Hello")
  assert_true(document_durability(model) == Some(Saving))
  let (model, _) = update(model, AutosaveElapsed(test_id(1)), emit, editor)
  let req_id = match model.active_doc() {
    Some({ save: Saving(id), .. }) => id
    _ => abort("expected Saving state")
  }
  let (model, _) = update(
    model,
    DocSaved(req_id, test_id(1), true),
    emit,
    editor,
  )
  assert_true(document_durability(model) == Some(Stored))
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
    fresh_id=() => test_id(2),
    now=() => test_time(2000.0),
  )
  assert_eq(model.workspace.find(test_id(1)), None)
  assert_true(model.workspace.find(test_id(2)) is Some(_))
  guard model.page is Editing(editing) else { abort("expected Editing") }
  assert_eq(editing.activation.id, test_id(2))
}

///|
test "deleting last document reconciles to a fresh empty document" {
  let editor = test_editor()
  let emit = test_emit()
  let model = boot_empty(first_document=Example("Note 1"))
  let (model, _) = update(model, DeleteRequested(test_id(1)), emit, editor)
  guard model.page is Editing(editing) else { abort("expected Editing") }
  assert_true(editing.deletion == DeleteConfirmation(test_id(1)))
  let (model, _) = update(
    model,
    DeleteConfirmed(test_id(1)),
    emit,
    editor,
    fresh_id=() => test_id(2),
    now=() => test_time(3000.0),
  )
  guard model.page is Editing(after) else { abort("expected Editing") }
  assert_eq(after.activation.id, test_id(2))
  assert_eq(model.active_text(), "")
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
    AccountResolved(Resolved(acct, "Alice")),
    emit,
    editor,
  )
  assert_eq(model.workspace.session, SignedIn(acct, "Alice"))
  let (model, _) = update(
    model,
    DiscoveryCompleted(
      acct,
      Discovered([
        Present(remote_id, test_rev(1.0), "# Remote Doc", test_time(5000.0)),
      ]),
    ),
    emit,
    editor,
  )
  assert_true(model.workspace.is_listed(remote_id))
  assert_true(model.workspace.is_remote_only(remote_id))
  // Select remote document via URL navigation
  let url = @url.parse("https://loomark.test/#/d/\{remote_id}") catch {
    _ => abort("invalid url")
  }
  let (model, _) = update(model, UrlChanged(url), emit, editor)
  assert_eq(model.workspace.opening_remote, Some(remote_id))
  let (model, _) = update(
    model,
    RemoteFetched(
      acct,
      remote_id,
      Found(
        Present(test_rev(1.0), "# Remote Doc\nFull body", test_time(5000.0)),
      ),
    ),
    emit,
    editor,
  )
  assert_eq(model.workspace.opening_remote, None)
  guard model.page is Editing(editing) else { abort("expected Editing") }
  assert_eq(editing.activation.id, remote_id)
  assert_eq(model.active_text(), "# Remote Doc\nFull body")
  assert_true(model.screen == Writing(AtDocument(remote_id)))
}

///|
test "sync lifecycle: link to account, deliver, and accept remote update" {
  let editor = test_editor()
  let emit = test_emit()
  let acct = test_account(1)
  let model = boot_empty(first_document=Example("Initial"))
  let (model, _) = update(
    model,
    AccountResolved(Resolved(acct, "Alice")),
    emit,
    editor,
  )
  let (model, _) = update(model, StartSync(test_id(1)), emit, editor)
  let req_id = match model.active_doc() {
    Some({ save: Saving(r), account: Some(_), .. }) => r
    _ => abort("expected Saving + linked account")
  }
  let (model, _) = update(
    model,
    DocSaved(req_id, test_id(1), true),
    emit,
    editor,
  )
  let op_id = match model.active_doc() {
    Some({ sync: Pending(_, _, op), .. }) => op.id
    _ => abort("expected Pending delivery after durable save")
  }
  let (model, _) = update(
    model,
    DeliveryCompleted(acct, test_id(1), op_id, Acknowledged(test_rev(1.0))),
    emit,
    editor,
  )
  assert_true(model.active_doc() is Some({ sync: Synced(_, "Initial"), .. }))
  // Remote has newer revision 2
  let (model, _) = update(
    model,
    RemoteFetched(
      acct,
      test_id(1),
      Found(Present(test_rev(2.0), "Updated remotely", test_time(9000.0))),
    ),
    emit,
    editor,
  )
  assert_true(
    model.active_doc()
    is Some({ sync: UpdateAvailable(_, Present(_, _, _)), .. }),
  )
  let (model, _) = update(model, AcceptRemote(test_id(1)), emit, editor)
  assert_eq(model.active_text(), "Updated remotely")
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
    fresh_id=() => test_id(7),
    now=() => test_time(4000.0),
  )
  assert_eq(model.imports_pending, 0)
  assert_eq(model.active_text(), "# Imported\nLine 2")
}
