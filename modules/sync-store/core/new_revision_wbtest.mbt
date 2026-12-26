///|
let same_text_id : DocumentId = test_id("1")

///|
let same_text_account : AccountId = test_account("user-1")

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
