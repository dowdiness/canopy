///|
let table_id : DocumentId = test_id("1")

///|
/// A document that agrees with the cloud on "agreed" at revision 3.
fn agreed_doc(text~ : String = "agreed", deleting~ : Bool = false) -> Doc {
  let time = test_time(100.0)
  {
    ..Doc::from_stored(
      StoredDoc::of_account(
        table_id,
        test_account("user-1"),
        text,
        time,
        baseline=Present(test_rev(3.0), "agreed", time),
        deleting~,
      ),
    ),
    must_read: true,
  }
}

///|
fn cloud_text(revision : Double, text : String) -> RemoteDocument {
  Present(test_rev(revision), text, test_time(900.0), path=None)
}

///|
test "what a read means for each state of the document" {
  let edited = agreed_doc(text="mine")
  let deleted = agreed_doc(deleting=true)
  let edited_and_deleted = agreed_doc(text="mine", deleting=true)
  let taken : (Doc, String) -> Doc = (doc, text) => {
    ..doc.with_baseline(Present(test_rev(4.0), text, test_time(900.0))),
    must_read: false,
  }
  let adopted : (Doc) -> Doc = doc => {
    ..taken(doc, "theirs"),
    text: "theirs",
    changed_at: test_time(900.0),
    deleting: false,
  }
  let read : (Doc) -> Doc = doc => { ..doc, must_read: false, }
  let theirs = cloud_text(4.0, "theirs")
  let removed : RemoteDocument = Deleted(test_rev(4.0))
  let cases = [
    // The text did not change, or both sides have the same.
    (agreed_doc(), cloud_text(4.0, "agreed"), taken(agreed_doc(), "agreed")),
    (edited, cloud_text(4.0, "agreed"), taken(edited, "agreed")),
    (edited, cloud_text(4.0, "mine"), taken(edited, "mine")),
    (deleted, cloud_text(4.0, "agreed"), taken(deleted, "agreed")),
    // Only the cloud changed.
    (agreed_doc(), theirs, { ..read(agreed_doc()), newer: Some(theirs), }),
    (deleted, theirs, adopted(deleted)),
    // The cloud does not have it any more.
    (agreed_doc(), removed, { ..read(agreed_doc()), newer: Some(removed), }),
    (edited, removed, { ..read(edited), newer: Some(removed), }),
    (deleted, removed, { ..read(deleted), newer: Some(removed), }),
    (edited, Missing, read(edited).with_baseline(Missing)),
    // An old answer.
    (edited, cloud_text(2.0, "theirs"), read(edited)),
  ]
  for i, item in cases {
    let (doc, remote, expected) = item
    guard doc.read(remote) is Same(next) else { fail("case \{i}: conflict") }
    assert_eq(next, expected, msg="case \{i}")
  }
  for doc in [edited, edited_and_deleted] {
    guard doc.read(theirs) is Conflict(next) else { fail("no conflict") }
    assert_eq(next, adopted(doc))
  }
}

///|
test "a version that was not accepted goes away once the cloud changes again" {
  let waiting = { ..agreed_doc(), newer: Some(cloud_text(4.0, "theirs")), }
  guard waiting.read(cloud_text(5.0, "agreed")) is Same(back) else {
    fail("no conflict expected")
  }
  assert_eq(back.sync_phase(), Some(Ready))
  // Older than the version that is waiting, although newer than the baseline.
  let latest = { ..agreed_doc(), newer: Some(cloud_text(6.0, "theirs")), }
  guard latest.read(cloud_text(5.0, "agreed")) is Same(same) else {
    fail("no conflict expected")
  }
  assert_eq(same.newer, latest.newer)
}

///|
test "sync phase follows from the facts" {
  let doc = { ..agreed_doc(), must_read: false, }
  let edited = { ..agreed_doc(text="mine"), must_read: false, }
  let theirs = cloud_text(4.0, "theirs")
  let pending : PendingOp = {
    id: (test_ids().operation_id)(),
    base_revision: BaseRevision::parse(3.0),
    content: Save("mine", test_time(100.0)),
  }
  let cases : Array[(Doc, SyncPhase)] = [
    (doc, Ready),
    (edited, Sending),
    (edited.with_pending(Some(pending)), Sending),
    ({ ..edited, offline: true, }, RetryWait),
    ({ ..edited, refused_text: Some("mine"), }, Paused(DocumentTooLarge)),
    ({ ..edited, refused_text: Some("other"), }, Sending),
    ({ ..doc, newer: Some(theirs), }, UpdateAvailable(theirs)),
    ({ ..edited, newer: Some(theirs), }, Diverged(theirs)),
  ]
  for item in cases {
    let (doc, phase) = item
    assert_eq(doc.sync_phase(), Some(phase))
  }
}

///|
/// A document that is stored, and the workspace of its account.
fn stored_workspace(doc : StoredDoc, ids~ : IdGen) -> Workspace {
  let { workspace, .. } = Workspace::empty().account_resolved(
    Resolved(test_account("user-1"), "Alice"),
    ids~,
  )
  workspace.load_storage([doc], ids~).workspace
}

///|
test "removing a document is tried again only when something is retried" {
  let ids = test_ids()
  // The cloud took the deletion, or never had the document.
  let ws = stored_workspace(
    StoredDoc::of_account(
      table_id,
      test_account("user-1"),
      "gone",
      test_time(100.0),
      deleting=true,
    ),
    ids~,
  )
  guard ws.docs.get(table_id)
    is Some({ writing: Some({ request, record: None, }), .. }) else {
    fail("expected the removal")
  }
  // One removal at a time.
  assert_eq(ws.advance(table_id, ids~).io, [])
  let { workspace: ws, io, .. } = ws.delete_completed(
    request,
    table_id,
    false,
    ids~,
  )
  assert_eq(io, [])
  assert_true(ws.find(table_id).unwrap().is_tombstone())
  let { io, .. } = ws.account_resolved(
    Resolved(test_account("user-1"), "Alice"),
    ids~,
  )
  assert_true(io is [Discover(_), DeleteDoc(_, _, _)])
}

///|
test "a deleted new document is read before it is forgotten" {
  let ids = test_ids()
  let account = test_account("user-1")
  // Somebody else already made a document with this ID.
  let ws = stored_workspace(
    StoredDoc::of_account(table_id, account, "mine", test_time(100.0)),
    ids~,
  )
  guard ws.find(table_id) is Some({ writing: Some({ request, .. }), .. }) else {
    fail("expected the change to be stored")
  }
  let { workspace: ws, io, .. } = ws.save_completed(
    request,
    table_id,
    true,
    ids~,
  )
  guard io is [Deliver(_, _, operation)] else {
    fail("expected a new document")
  }
  let { workspace: ws, .. } = ws.delete(table_id, ids~).stored(ids~)
  let { workspace: ws, io, .. } = ws
    .delivery_completed(account, table_id, operation.id, RevisionConflict, ids~)
    .stored(ids~)
  assert_eq(io, [FetchRemote(account, table_id, None)])
  assert_true(ws.find(table_id).unwrap().is_tombstone())
}

///|
test "an answer after signing out frees the document and shows nothing" {
  let ids = test_ids()
  let account = test_account("user-1")
  let entry : RemoteEntry = Present(
    table_id,
    test_rev(4.0),
    "theirs",
    test_time(900.0),
    path=None,
  )
  let stored = agreed_doc(text="mine").record()
  let ws = { ..stored_workspace(stored, ids~), docs: Map([]), }
  let ws = { ..ws, remote_catalog: Map([(table_id, entry)]), }
  let { workspace: reading, io, .. } = ws.load_storage([stored], ids~)
  assert_eq(io, [FetchRemote(account, table_id, None)])
  for
    result in (
      [Found(cloud_text(4.0, "theirs")), AccountChanged] : Array[RemoteResult]) {
    let { workspace: left, .. } = reading.account_resolved(
      Resolved(test_account("user-2"), "Bob"),
      ids~,
    )
    let { workspace: left, io, events, } = left.document_fetched(
      account,
      table_id,
      result,
      ids~,
    )
    assert_eq((io, events), ([], []))
    assert_eq(left.session, SignedIn(test_account("user-2"), "Bob"))
    let { io, .. } = left.account_resolved(Resolved(account, "Alice"), ids~)
    assert_eq(io, [Discover(account), FetchRemote(account, table_id, None)])
  }
}

///|
test "a deletion that a refusal of the text does not concern is sent" {
  let ids = test_ids()
  let account = test_account("user-1")
  let ws = stored_workspace(agreed_doc().record(), ids~)
  let { workspace: ws, .. } = ws.edit(table_id, "large", test_time(200.0))
  let { workspace: ws, io, .. } = ws
    .autosave_elapsed(table_id, ids~)
    .stored(ids~)
  guard io is [Deliver(_, _, operation)] else { fail("expected a change") }
  let { workspace: ws, io, .. } = ws
    .delivery_completed(account, table_id, operation.id, DocumentTooLarge, ids~)
    .stored(ids~)
  assert_eq(io, [])
  // The refused text is not sent again, but newer versions are still read.
  let { io, .. } = ws.discovery_completed(
    account,
    Discovered([
      Present(table_id, test_rev(4.0), "theirs", test_time(900.0), path=None),
    ]),
    ids~,
  )
  assert_eq(io, [FetchRemote(account, table_id, None)])
  let { io, .. } = ws.delete(table_id, ids~).stored(ids~)
  assert_true(io is [Deliver(_, _, { content: Delete, .. })])
}

///|
test "deleting a document with a waiting version reads it again" {
  let ids = test_ids()
  let account = test_account("user-1")
  let ws = stored_workspace(agreed_doc().record(), ids~)
  let theirs = Found(cloud_text(4.0, "theirs"))
  let { workspace: ws, .. } = ws.remote_fetched(account, table_id, theirs, ids~)
  assert_true(
    ws.find(table_id).unwrap().sync_phase() is Some(UpdateAvailable(_)),
  )
  let { workspace: ws, io, .. } = ws.delete(table_id, ids~).stored(ids~)
  assert_eq(io, [FetchRemote(account, table_id, None)])
  // Somebody edited it, so it comes back.
  let { workspace: ws, .. } = ws.document_fetched(
    account,
    table_id,
    theirs,
    ids~,
  )
  let doc = ws.find(table_id).unwrap()
  assert_eq((doc.text, doc.is_deleting()), ("theirs", false))
}

///|
test "a conflict that is found during a write is stored after it" {
  let ids = test_ids()
  let account = test_account("user-1")
  let ws = stored_workspace(agreed_doc().record(), ids~)
  let ws = ws.with_doc({ ..ws.docs[table_id], must_read: true, })
  let { workspace: ws, io, .. } = ws.advance(table_id, ids~)
  assert_eq(io, [FetchRemote(account, table_id, None)])
  let { workspace: ws, .. } = ws.edit(table_id, "mine", test_time(200.0))
  let { workspace: ws, io, .. } = ws.autosave_elapsed(table_id, ids~)
  guard io is [SaveDoc(request, _)] else { fail("expected a local write") }
  let { workspace: ws, io, events, } = ws.document_fetched(
    account,
    table_id,
    Found(cloud_text(4.0, "theirs")),
    ids~,
  )
  guard events is [Forked(_, recovery)] else { fail("expected a conflict") }
  assert_eq(io, [])
  // Not even typing in the recovery document starts a second write.
  let { workspace: typing, .. } = ws.edit(recovery, "more", test_time(300.0))
  assert_eq(typing.autosave_elapsed(recovery, ids~).io, [])
  // Storing the edit does not matter any more, whether it works or not.
  for ok in [true, false] {
    let { io, .. } = ws.save_completed(request, table_id, ok, ids~)
    assert_true(
      io is [CommitFork(_, { text: "mine", .. }, { text: "theirs", .. })],
    )
  }
}

///|
test "a document is removed from where it is stored" {
  // Its deletion comes after, or during, a write for the account that fails.
  for during in [false, true] {
    let ids = test_ids()
    let ws = stored_workspace(
      StoredDoc::on_device(table_id, "mine", test_time(100.0)),
      ids~,
    )
    let { workspace: ws, io, .. } = ws.link_to_account(table_id, ids~)
    guard io is [SaveDoc(request, _)] else { fail("expected a local write") }
    let ws = if during { ws.delete(table_id, ids~).workspace } else { ws }
    let failed = ws.save_completed(request, table_id, false, ids~)
    let { io, .. } = if during {
      failed
    } else {
      failed.workspace.delete(table_id, ids~)
    }
    assert_true(io is [DeleteDoc(_, _, None)])
  }
}

///|
/// A conflict whose two documents are being stored.
fn storing_conflict(ids~ : IdGen) -> (Workspace, Int32, DocumentId) raise {
  let ws = stored_workspace(agreed_doc().record(), ids~)
  let { workspace: ws, .. } = ws.edit(table_id, "mine", test_time(200.0))
  let { workspace: ws, io, .. } = ws.remote_fetched(
    test_account("user-1"),
    table_id,
    Found(cloud_text(4.0, "theirs")),
    ids~,
  )
  guard io is [CommitFork(request, recovery, _)] else {
    fail("expected a conflict")
  }
  (ws, request, recovery.id)
}

///|
test "what changed while a conflict was not stored is tried at once" {
  let ids = test_ids()
  let (ws, request, recovery) = storing_conflict(ids~)
  let edited = ws.edit(recovery, "more", test_time(300.0)).workspace.autosave_elapsed(
      recovery,
      ids~,
    ).workspace
  let { workspace: edited, io, .. } = edited.fork_committed(
    request,
    table_id,
    recovery,
    false,
    ids~,
  )
  guard io is [CommitFork(again, { text: "more", .. }, _)] else {
    fail("expected the edit to be stored")
  }
  let { workspace: edited, io, .. } = edited.fork_committed(
    again,
    table_id,
    recovery,
    false,
    ids~,
  )
  assert_eq(io, [])
  for id in [table_id, recovery] {
    assert_eq(edited.find(id).unwrap().save_state(), SaveFailed)
  }
  // The same for the deletion of the original, which is then given up.
  let deleting = ws.delete(table_id, ids~).workspace
  let { workspace: deleting, io, .. } = deleting.fork_committed(
    request,
    table_id,
    recovery,
    false,
    ids~,
  )
  guard io is [CommitFork(again, _, { deleting: true, .. })] else {
    fail("expected the deletion to be stored")
  }
  let { workspace: deleting, io, events, } = deleting.fork_committed(
    again,
    table_id,
    recovery,
    false,
    ids~,
  )
  assert_eq((io, events), ([], [DeleteSaveFailed(table_id)]))
  assert_false(deleting.find(table_id).unwrap().is_deleting())
}

///|
test "a deletion by both sides that cannot be stored here can be accepted" {
  let ids = test_ids()
  let account = test_account("user-1")
  let removed : RemoteDocument = Deleted(test_rev(4.0))
  let ws = stored_workspace(agreed_doc().record(), ids~)
  let ws = ws.with_doc({ ..ws.docs[table_id], must_read: true, })
  let { workspace: ws, .. } = ws.advance(table_id, ids~)
  let { workspace: ws, io, .. } = ws.delete(table_id, ids~)
  guard io is [SaveDoc(request, _)] else { fail("expected a local write") }
  let { workspace: ws, .. } = ws.document_fetched(
    account,
    table_id,
    Found(removed),
    ids~,
  )
  let { workspace: ws, events, .. } = ws.save_completed(
    request,
    table_id,
    false,
    ids~,
  )
  assert_eq(events, [DeleteSaveFailed(table_id)])
  assert_eq(
    ws.find(table_id).unwrap().sync_phase(),
    Some(UpdateAvailable(removed)),
  )
}

///|
test "a deletion that the cloud accepted is not read again" {
  let ids = test_ids()
  let account = test_account("user-1")
  let ws = stored_workspace(agreed_doc().record(), ids~)
  let { workspace: ws, io, .. } = ws.delete(table_id, ids~).stored(ids~)
  guard io is [Deliver(_, _, operation)] else { fail("expected a deletion") }
  let { workspace: ws, io, .. } = ws.delivery_completed(
    account,
    table_id,
    operation.id,
    Acknowledged(test_rev(4.0)),
    ids~,
  )
  guard io is [DeleteDoc(request, _, _)] else { fail("expected the removal") }
  let { workspace: ws, .. } = ws.delete_completed(
    request,
    table_id,
    false,
    ids~,
  )
  let { workspace: ws, io, .. } = ws.discovery_completed(
    account,
    Discovered([Deleted(table_id, test_rev(4.0))]),
    ids~,
  )
  assert_eq(io, [])
  assert_true(ws.retry_save(table_id, ids~).io is [DeleteDoc(_, _, _)])
}

///|
test "an opened document that the list shows newer is read again" {
  let ids = test_ids()
  let account = test_account("user-1")
  let { workspace: ws, .. } = Workspace::empty().account_resolved(
    Resolved(account, "Alice"),
    ids~,
  )
  let { workspace: ws, .. } = ws.open_remote(table_id)
  let { workspace: ws, .. } = ws.discovery_completed(
    account,
    Discovered([
      Present(table_id, test_rev(4.0), "newer", test_time(900.0), path=None),
    ]),
    ids~,
  )
  let { io, events, .. } = ws
    .opening_fetched(account, table_id, Found(cloud_text(3.0, "older")))
    .stored(ids~)
  assert_eq(events, [RemoteOpened(table_id)])
  assert_eq(io, [FetchRemote(account, table_id, None)])
}
