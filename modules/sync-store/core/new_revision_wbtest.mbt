// A document's revision can go up while its text stays the same, as it does when
// another device moves its file.

///|
let same_text_id : DocumentId = test_id("1")

///|
let same_text_account : AccountId = test_account("user-1")

///|
fn Workspace::fetched(
  self : Workspace,
  revision : Double,
  text : String,
  ids~ : IdGen,
) -> Transition {
  self.remote_fetched(
    same_text_account,
    same_text_id,
    Found(
      Present(
        test_rev(revision),
        text,
        test_time(100.0),
        path=Some(
          @protocol.DocumentPath::parse("notes/plan.md") catch {
            _ => abort("")
          },
        ),
      ),
    ),
    ids~,
  )
}

///|
fn Workspace::delivered(
  self : Workspace,
  operation : PendingOp,
  result : DeliveryResult,
  ids~ : IdGen,
) -> Transition {
  self.delivery_completed(
    same_text_account,
    same_text_id,
    operation.id,
    result,
    ids~,
  )
}

///|
/// Finish the local writes that `transition` leads to, and expect the workspace
/// to send exactly one change after them.
fn saved_and_sent(
  transition : Transition,
  ids~ : IdGen,
) -> (Workspace, PendingOp) raise {
  for current = transition {
    match current.io {
      [SaveDoc(request, _)] =>
        continue current.workspace.save_completed(
            request,
            same_text_id,
            true,
            ids~,
          )
      [Deliver(_, _, operation)] => break (current.workspace, operation)
      _ => fail("expected a local write or one change to be sent")
    }
  }
}

///|
/// "v1" is in the cloud at revision 1; "v2" was typed and is on its way.
fn sending_an_edit(ids~ : IdGen) -> (Workspace, PendingOp) raise {
  let ws = setup_synced_doc(same_text_id, same_text_account, "v1", 1.0)
  let { workspace: ws, .. } = ws.edit(same_text_id, "v2", test_time(200.0))
  saved_and_sent(ws.autosave_elapsed(same_text_id, ids~), ids~)
}

///|
test "an edit refused for a new revision of the same text is sent again" {
  let ids = test_ids()
  let (ws, operation) = sending_an_edit(ids~)
  let { workspace: ws, .. } = ws.delivered(operation, RevisionConflict, ids~)
  let transition = ws.fetched(2.0, "v1", ids~)
  assert_eq(transition.events, [])
  let (ws, again) = saved_and_sent(transition, ids~)
  assert_eq(again.base_revision.value(), 2.0)
  assert_eq(again.content, Save("v2", test_time(200.0)))
  let { workspace: ws, .. } = ws.delivered(
    again,
    Acknowledged(test_rev(3.0)),
    ids~,
  )
  assert_eq(ws.docs().count(), 1)
}

///|
test "a new revision of the same text leaves unsaved typing alone" {
  let ids = test_ids()
  let ws = setup_synced_doc(same_text_id, same_text_account, "v1", 1.0)
  let { workspace: ws, .. } = ws.edit(same_text_id, "v2", test_time(200.0))
  let before = ws.find(same_text_id).unwrap()
  let { workspace: ws, io, events, } = ws.fetched(2.0, "v1", ids~)
  assert_eq(io, [])
  assert_eq(events, [])
  let after = ws.find(same_text_id).unwrap()
  assert_eq(after.baseline().revision(), Some(test_rev(2.0)))
  assert_eq({ ..after, replica: before.replica, }, before)
  let (_, operation) = saved_and_sent(
    ws.autosave_elapsed(same_text_id, ids~),
    ids~,
  )
  assert_eq(operation.base_revision.value(), 2.0)
}

///|
test "a conflict ends when the cloud has the text from before it again" {
  let ids = test_ids()
  let ws = setup_synced_doc(same_text_id, same_text_account, "v1", 1.0)
  let { workspace: ws, io, .. } = ws.fetched(2.0, "theirs", ids~)
  guard io is [SaveDoc(request, _)] else { fail("expected a local write") }
  let { workspace: ws, .. } = ws.save_completed(
    request,
    same_text_id,
    true,
    ids~,
  )
  let { workspace: ws, .. } = ws.edit(same_text_id, "v2", test_time(200.0))
  assert_true(ws.find(same_text_id).unwrap().sync_phase() is Some(Diverged(_)))
  let { workspace: ws, .. } = ws.fetched(3.0, "v1", ids~)
  let (_, operation) = saved_and_sent(
    ws.autosave_elapsed(same_text_id, ids~),
    ids~,
  )
  assert_eq(operation.base_revision.value(), 3.0)
}

///|
/// The change may have arrived, and somebody may have taken it back.
test "the old text is a conflict while the answer to a change is missing" {
  let ids = test_ids()
  let (sending, operation) = sending_an_edit(ids~)
  let { workspace: waiting, .. } = sending.delivered(
    operation,
    Unavailable,
    ids~,
  )
  let { workspace: typing, .. } = waiting.edit(
    same_text_id,
    "v3",
    test_time(300.0),
  )
  for ws in [sending, waiting, typing] {
    assert_true(ws.fetched(3.0, "v1", ids~).events is [Forked(_, _)])
  }
}

///|
test "typing after a lost answer sends the unanswered change first" {
  let ids = test_ids()
  let (ws, first) = sending_an_edit(ids~)
  let { workspace: ws, .. } = ws.delivered(first, Unavailable, ids~)
  let { workspace: ws, .. } = ws.edit(same_text_id, "v3", test_time(300.0))
  let (ws, again) = saved_and_sent(
    ws.autosave_elapsed(same_text_id, ids~),
    ids~,
  )
  assert_eq(again, first)
  let (_, next) = saved_and_sent(
    ws.delivered(again, Acknowledged(test_rev(2.0)), ids~),
    ids~,
  )
  assert_eq(next.base_revision.value(), 2.0)
  assert_eq(next.content, Save("v3", test_time(300.0)))
}

///|
test "a text that is too large does not hold back a newer one" {
  let ids = test_ids()
  let (ws, large) = sending_an_edit(ids~)
  let { workspace: ws, .. } = ws.edit(same_text_id, "small", test_time(300.0))
  let (_, next) = saved_and_sent(
    ws.delivered(large, DocumentTooLarge, ids~),
    ids~,
  )
  assert_eq(next.content, Save("small", test_time(300.0)))
}

///|
test "a deletion reaches the cloud although the document moved meanwhile" {
  for edited in [false, true] {
    let ids = test_ids()
    let ws = setup_synced_doc(same_text_id, same_text_account, "v1", 1.0)
    let ws = if edited {
      ws.edit(same_text_id, "v2", test_time(200.0)).workspace
    } else {
      ws
    }
    let deleting = ws.delete(same_text_id, ids~)
    // The new revision arrives before the deletion is stored on this device.
    let { workspace: ws, io, events, } = deleting.workspace.fetched(
      2.0,
      "v1",
      ids~,
    )
    assert_eq(ws, deleting.workspace)
    assert_eq(io, [])
    assert_eq(events, [])
    let (ws, refused) = saved_and_sent({ ..deleting, workspace: ws, }, ids~)
    assert_eq(refused.content, Delete)
    let { workspace: ws, .. } = ws.delivered(refused, RevisionConflict, ids~)
    let (ws, deletion) = saved_and_sent(ws.fetched(2.0, "v1", ids~), ids~)
    assert_eq(deletion.content, Delete)
    assert_eq(deletion.base_revision.value(), 2.0)
    let { io, .. } = ws.delivered(deletion, Acknowledged(test_rev(3.0)), ids~)
    assert_true(io is [DeleteDoc(_, _, _)])
  }
}
