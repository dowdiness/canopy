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
  let { workspace, io, .. } = transition.stored(ids~)
  guard io is [Deliver(_, _, operation)] else {
    fail("expected one change to be sent")
  }
  (workspace, operation)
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
  let { workspace: ws, .. } = ws
    .delivered(operation, RevisionConflict, ids~)
    .stored(ids~)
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
  assert_true(after.typing)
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
  let { workspace: ws, .. } = ws.fetched(2.0, "theirs", ids~)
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
/// "v2" arrived, its answer did not, and somebody took it back.
test "a change that was taken back is a conflict with newer typing" {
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
  // Only the answer tells what the text in the cloud means, so it is not read.
  for ws in [sending, waiting, typing] {
    let { workspace: ws, io, .. } = ws.discovery_completed(
      same_text_account,
      Discovered([
        Present(same_text_id, test_rev(3.0), "v1", test_time(100.0), path=None),
      ]),
      ids~,
    )
    assert_eq(io, [])
    assert_true(ws.find(same_text_id).unwrap().must_read)
  }
  let (ws, again) = saved_and_sent(
    typing.autosave_elapsed(same_text_id, ids~),
    ids~,
  )
  let (ws, newer) = saved_and_sent(
    ws.delivered(again, Acknowledged(test_rev(2.0)), ids~),
    ids~,
  )
  let { workspace: ws, .. } = ws
    .delivered(newer, RevisionConflict, ids~)
    .stored(ids~)
  assert_true(ws.fetched(3.0, "v1", ids~).events is [Forked(_, _)])
}

///|
test "going back to the old text after a lost answer reaches the cloud" {
  let ids = test_ids()
  let (ws, first) = sending_an_edit(ids~)
  let { workspace: ws, .. } = ws.delivered(first, Unavailable, ids~)
  let { workspace: ws, .. } = ws.edit(same_text_id, "v1", test_time(300.0))
  let (ws, again) = saved_and_sent(
    ws.autosave_elapsed(same_text_id, ids~),
    ids~,
  )
  assert_eq(again, first)
  let (_, undo) = saved_and_sent(
    ws.delivered(again, Acknowledged(test_rev(2.0)), ids~),
    ids~,
  )
  assert_eq(undo.content, Save("v1", test_time(300.0)))
}

///|
test "an old read does not take a newer revision back" {
  let ids = test_ids()
  let ws = setup_synced_doc(same_text_id, same_text_account, "v2", 3.0)
  let { workspace, io, .. } = ws.fetched(2.0, "v1", ids~)
  assert_eq(workspace, ws)
  assert_eq(io, [])
}

///|
test "an answer that nobody waits for is ignored" {
  let ids = test_ids()
  let ws = setup_synced_doc(same_text_id, same_text_account, "v1", 1.0)
  let { workspace, io, .. } = ws.document_fetched(
    same_text_account,
    same_text_id,
    Found(Deleted(test_rev(2.0))),
    ids~,
  )
  assert_eq(workspace, ws)
  assert_eq(io, [])
}

///|
test "a deletion waits for the answer to an earlier change" {
  // Deleted while the change is on its way, or after its answer was lost. The
  // answer comes before or after the deletion is stored.
  for lost in [false, true] {
    for answered_first in [false, true] {
      guard !(lost && answered_first) else { continue }
      let ids = test_ids()
      let (ws, change) = sending_an_edit(ids~)
      let ws = if lost {
        ws.delivered(change, Unavailable, ids~).workspace
      } else {
        ws
      }
      let deleting = ws.delete(same_text_id, ids~)
      let answer = Acknowledged(test_rev(2.0))
      let transition = if answered_first {
        let { workspace, io, .. } = deleting.workspace.delivered(
          change,
          answer,
          ids~,
        )
        assert_eq(io, [])
        { ..deleting, workspace, }
      } else {
        guard deleting.io is [SaveDoc(request, stored), .. sent] else {
          fail("expected a local write")
        }
        let again : Array[IoEffect] = if lost {
          [Deliver(same_text_account, same_text_id, change)]
        } else {
          []
        }
        assert_eq(sent.to_owned(), again)
        // A restart in between still knows both.
        guard decode_storage_entry(doc_storage_key(stored), encode_doc(stored))
          is Some(reloaded) else {
          fail("expected a stored document")
        }
        assert_true(reloaded.deleting)
        assert_eq(reloaded.pending(), Some(change))
        let { workspace: ws, io, .. } = deleting.workspace.save_completed(
          request,
          same_text_id,
          true,
          ids~,
        )
        assert_true(ws.find(same_text_id).unwrap().is_tombstone())
        assert_eq(io, [])
        ws.delivered(change, answer, ids~)
      }
      let (_, deletion) = saved_and_sent(transition, ids~)
      assert_eq(deletion.content, Delete)
      assert_eq(deletion.base_revision.value(), 2.0)
    }
  }
}

///|
test "a deletion whose earlier change was refused is still sent" {
  let ids = test_ids()
  let (ws, change) = sending_an_edit(ids~)
  let deleting = ws.delete(same_text_id, ids~)
  let { workspace: ws, .. } = deleting.workspace
    .delivered(change, RevisionConflict, ids~)
    .stored(ids~)
  let { workspace: ws, .. } = ws.fetched(2.0, "v2", ids~)
  let (_, deletion) = saved_and_sent({ ..deleting, workspace: ws, }, ids~)
  assert_eq(deletion.content, Delete)
}

///|
test "a new document that is deleted before its answer leaves the cloud too" {
  for result in [Acknowledged(test_rev(1.0)), DocumentTooLarge] {
    let ids = test_ids()
    let { workspace: ws, .. } = Workspace::empty().account_resolved(
      Resolved(same_text_account, "Alice"),
      ids~,
    )
    let { workspace: ws, io, .. } = ws
      .import_doc(same_text_id, "v1", test_time(100.0), ids~)
      .unwrap()
    guard io is [SaveDoc(request, _)] else { fail("expected a local write") }
    let { workspace: ws, .. } = ws.save_completed(
      request,
      same_text_id,
      true,
      ids~,
    )
    let (ws, create) = saved_and_sent(
      ws.link_to_account(same_text_id, ids~),
      ids~,
    )
    let { workspace: ws, io, .. } = ws.delete(same_text_id, ids~)
    guard io is [SaveDoc(request, _)] else { fail("expected a local write") }
    let { workspace: ws, .. } = ws.save_completed(
      request,
      same_text_id,
      true,
      ids~,
    )
    let answered = ws.delivered(create, result, ids~)
    if result is DocumentTooLarge {
      // It never reached the cloud, so only this device has to forget it.
      assert_true(answered.io is [DeleteDoc(_, _, _)])
    } else {
      let (_, deletion) = saved_and_sent(answered, ids~)
      assert_eq(deletion.content, Delete)
    }
  }
}

///|
/// A deletion that the server refused, waiting for what the cloud has now.
fn refused_deletion(ids~ : IdGen) -> Workspace raise {
  let ws = setup_synced_doc(same_text_id, same_text_account, "v1", 1.0)
  let (ws, deletion) = saved_and_sent(ws.delete(same_text_id, ids~), ids~)
  ws.delivered(deletion, RevisionConflict, ids~).stored(ids~).workspace
}

///|
test "a document somebody edited comes back instead of being deleted" {
  let ids = test_ids()
  let { workspace: ws, io, .. } = refused_deletion(ids~).fetched(
    2.0,
    "theirs",
    ids~,
  )
  assert_true(io is [SaveDoc(_, _)])
  let doc = ws.find(same_text_id).unwrap()
  assert_eq(doc.text, "theirs")
  assert_false(doc.is_deleting())
  assert_eq(doc.sync_phase(), Some(Ready))
}

///|
test "a document that both sides deleted is forgotten" {
  let ids = test_ids()
  let { io, .. } = refused_deletion(ids~).remote_fetched(
    same_text_account,
    same_text_id,
    Found(Deleted(test_rev(2.0))),
    ids~,
  )
  assert_true(io is [DeleteDoc(_, _, _)])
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
    ws.delivered(large, DocumentTooLarge, ids~).workspace.autosave_elapsed(
      same_text_id,
      ids~,
    ),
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
    let (ws, refused) = saved_and_sent(deleting, ids~)
    assert_eq(refused.content, Delete)
    let { workspace: ws, .. } = ws
      .delivered(refused, RevisionConflict, ids~)
      .stored(ids~)
    let (ws, deletion) = saved_and_sent(ws.fetched(2.0, "v1", ids~), ids~)
    assert_eq(deletion.content, Delete)
    assert_eq(deletion.base_revision.value(), 2.0)
    let { io, .. } = ws.delivered(deletion, Acknowledged(test_rev(3.0)), ids~)
    assert_true(io is [DeleteDoc(_, _, _)])
  }
}

///|
test "a refused deletion that could not be stored again is not forgotten" {
  let ids = test_ids()
  let { workspace: ws, io, .. } = refused_deletion(ids~).fetched(
    2.0,
    "v1",
    ids~,
  )
  guard io is [SaveDoc(request, _)] else { fail("expected a local write") }
  let { workspace: ws, .. } = ws.save_completed(
    request,
    same_text_id,
    false,
    ids~,
  )
  let (_, deletion) = saved_and_sent(ws.flush_all(ids~), ids~)
  assert_eq(deletion.content, Delete)
}

///|
test "undoing to a stored text that the cloud does not have sends it" {
  let ids = test_ids()
  let (ws, operation) = sending_an_edit(ids~)
  let { workspace: ws, .. } = ws
    .delivered(operation, RevisionConflict, ids~)
    .stored(ids~)
  let { workspace: ws, .. } = ws.edit(same_text_id, "v3", test_time(300.0))
  let { workspace: ws, .. } = ws.fetched(2.0, "v1", ids~)
  let { workspace: ws, io, .. } = ws.edit(same_text_id, "v2", test_time(400.0))
  assert_true(io is [ScheduleAutosave(_, _)])
  let (_, again) = saved_and_sent(ws.autosave_elapsed(same_text_id, ids~), ids~)
  assert_eq(again.content, Save("v2", test_time(200.0)))
}

///|
test "a second conflict waits until the first is stored" {
  let ids = test_ids()
  let ws = setup_synced_doc(same_text_id, same_text_account, "v1", 1.0)
  let { workspace: ws, .. } = ws.edit(same_text_id, "v2", test_time(200.0))
  let { workspace: ws, io, .. } = ws.fetched(2.0, "theirs", ids~)
  guard io is [CommitFork(request, recovery, _)] else {
    fail("expected a recovery document")
  }
  let { workspace: ws, .. } = ws.edit(same_text_id, "v3", test_time(300.0))
  let entry : RemoteEntry = Present(
    same_text_id,
    test_rev(3.0),
    "theirs again",
    test_time(100.0),
    path=None,
  )
  let { workspace: ws, io, .. } = ws.discovery_completed(
    same_text_account,
    Discovered([entry]),
    ids~,
  )
  assert_eq(io, [])
  let { workspace: ws, io, .. } = ws.fork_committed(
    request,
    same_text_id,
    recovery.id,
    true,
    ids~,
  )
  assert_true(ws.find(recovery.id).unwrap().save_state() is Saved)
  assert_eq(io, [FetchRemote(same_text_account, same_text_id, None)])
}
