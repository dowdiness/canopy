///|
fn test_ids() -> IdGen {
  let doc_seq = Ref(1)
  let op_seq = Ref(1)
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
      DocumentId::parse("10000000-0000-4000-8000-" + pad12(n)) catch {
        _ => abort("invalid test doc uuid")
      }
    },
    operation_id: () => {
      let n = op_seq.val
      op_seq.val = n + 1
      OperationId::parse("20000000-0000-4000-8000-" + pad12(n)) catch {
        _ => abort("invalid test op uuid")
      }
    },
  }
}

///|
fn test_id(suffix : String) -> DocumentId {
  DocumentId::parse("11111111-1111-4111-8111-11111111111" + suffix) catch {
    _ => abort("invalid test uuid")
  }
}

///|
fn test_account(name : String) -> AccountId {
  AccountId::parse(name) catch {
    _ => abort("invalid account")
  }
}

///|
fn test_time(ms : Double) -> ChangeTime {
  ChangeTime::parse(ms) catch {
    _ => abort("invalid time")
  }
}

///|
fn test_rev(n : Double) -> SavedRevision {
  SavedRevision::parse(n) catch {
    _ => abort("invalid rev")
  }
}

///|
fn setup_synced_doc(
  id : DocumentId,
  acc : AccountId,
  text : String,
  rev : Double,
) -> Workspace {
  let ids = test_ids()
  let { workspace: ws, .. } = Workspace::empty().account_resolved(
    Resolved(acc, "Alice"),
    ids~,
  )
  let { workspace: ws, io: eff, .. } = ws
    .import_doc(id, text, test_time(100.0), ids~)
    .unwrap()
  guard eff is [SaveDoc(r1, _)] else { abort("expected SaveDoc") }
  let { workspace: ws, .. } = ws.save_completed(r1, id, true, ids~)
  let { workspace: ws, io: eff, .. } = ws.link_to_account(id, ids~)
  guard eff is [SaveDoc(r2, _)] else { abort("expected WAL SaveDoc on link") }
  let { workspace: ws, io: eff, .. } = ws.save_completed(r2, id, true, ids~)
  guard eff is [Deliver(_, _, op)] else { abort("expected Deliver after WAL") }
  let { workspace: ws, io: eff, .. } = ws.delivery_completed(
    acc,
    id,
    op.id,
    Acknowledged(test_rev(rev)),
    ids~,
  )
  guard eff is [SaveDoc(r3, _)] else { abort("expected SaveDoc after ack") }
  let { workspace: ws, .. } = ws.save_completed(r3, id, true, ids~)
  ws
}

///|
/// Let the server give `result` to a read of `id`. A document that is not being
/// read yet is read because the list shows a new revision.
fn Workspace::remote_fetched(
  self : Workspace,
  account : AccountId,
  id : DocumentId,
  result : RemoteResult,
  ids~ : IdGen,
) -> Transition {
  if self.remote_open == Fetching(id) {
    return self.opening_fetched(account, id, result)
  }
  guard self.docs.get(id) is Some(doc) else { abort("no document to read") }
  let asked = self.with_doc({ ..doc, must_read: true, }).advance(id, ids~)
  let started = asked.io.filter(effect => !(effect is FetchRemote(_, _, _)))
  let answered = asked.workspace.document_fetched(account, id, result, ids~)
  { ..answered, io: [..started, ..answered.io], }
}

///|
/// Let the local writes of `transition` and the ones that follow succeed. What
/// is left to do is in `io`.
fn Transition::stored(self : Transition, ids~ : IdGen) -> Transition {
  let writes = [..self.io]
  let io : Array[IoEffect] = []
  let events = [..self.events]
  let mut workspace = self.workspace
  let mut steps = 0
  while !writes.is_empty() {
    steps += 1
    guard steps < 100 else { abort("local writes never end") }
    let response : Response = match writes.remove(0) {
      SaveDoc(request, doc) => DocSaved(request, doc.id, true)
      CommitFork(request, recovery, original) =>
        ForkCommitted(request, original.id, recovery.id, true)
      DeleteDoc(request, id, _) => DocDeleted(request, id, true)
      other => {
        io.push(other)
        continue
      }
    }
    let next = workspace.apply_response(response, ids~)
    workspace = next.workspace
    writes.append(next.io)
    events.append(next.events)
  }
  { workspace, io, events, }
}

///|
fn StoredDoc::pending(self : StoredDoc) -> PendingOp? {
  self.replica.bind(replica => replica.pending)
}

///|
fn StoredDoc::baseline(self : StoredDoc) -> Baseline {
  self.replica.map_or(Missing, replica => replica.baseline)
}

///|
test "create, edit, autosave, link, and sync lifecycle" {
  let ids = test_ids()
  let id = test_id("1")
  let acc = test_account("user-1")
  let { workspace: ws, io: eff, .. } = Workspace::empty()
    .create_doc(id, "# Hello", test_time(200.0))
    .unwrap()
  assert_true(eff is [ScheduleAutosave(did, _)] && did == id)
  assert_true(ws.is_listed(id))

  let { workspace: ws, io: eff, .. } = ws.autosave_elapsed(id, ids~)
  guard eff is [SaveDoc(req_id, doc)] else { fail("expected SaveDoc") }
  assert_eq(doc.text, "# Hello")
  let { workspace: ws, io: eff, .. } = ws.save_completed(req_id, id, true, ids~)
  assert_eq(eff, [])
  assert_eq(ws.local_durability(), Durable)

  // Sign in and link document to account (1 WAL SaveDoc stages op, then save_completed delivers)
  let { workspace: ws, io: eff, .. } = ws.account_resolved(
    Resolved(acc, "Alice"),
    ids~,
  )
  assert_eq(eff, [Discover(acc)])
  let { workspace: ws, io: eff, .. } = ws.link_to_account(id, ids~)
  guard eff is [SaveDoc(req2, linked)] else { fail("expected SaveDoc on link") }
  assert_true(linked.pending() is Some(_))
  assert_eq(ws.find(id).unwrap().account(), Some(acc))
  let { workspace: ws, io: eff, .. } = ws.save_completed(req2, id, true, ids~)
  guard eff is [Deliver(d_acc, d_id, op)] else {
    fail("expected Deliver after WAL commit")
  }
  assert_eq(d_acc, acc)
  assert_eq(d_id, id)
  assert_eq(op.base_revision.value(), 0.0)

  // Acknowledge delivery
  let { workspace: ws, io: eff, .. } = ws.delivery_completed(
    acc,
    id,
    op.id,
    Acknowledged(test_rev(1.0)),
    ids~,
  )
  guard eff is [SaveDoc(req3, synced)] else {
    fail("expected SaveDoc after ack")
  }
  assert_eq(
    synced.baseline(),
    Present(test_rev(1.0), "# Hello", test_time(200.0)),
  )
  assert_eq(synced.pending(), None)
  let { workspace: ws, .. } = ws.save_completed(req3, id, true, ids~)
  assert_eq(
    ws.find(id).unwrap().baseline(),
    Present(test_rev(1.0), "# Hello", test_time(200.0)),
  )
  assert_eq(ws.find(id).unwrap().sync_phase(), Some(Ready))
}

///|
test "conflict detection forks local edits and adopts remote revision" {
  let ids = test_ids()
  let id = test_id("2")
  let acc = test_account("user-1")
  let { workspace: ws, .. } = Workspace::empty().account_resolved(
    Resolved(acc, "Alice"),
    ids~,
  )
  let { workspace: ws, io: eff, .. } = ws
    .import_doc(id, "v1", test_time(100.0), ids~)
    .unwrap()
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let { workspace: ws, .. } = ws.save_completed(r1, id, true, ids~)
  let { workspace: ws, io: eff, .. } = ws.link_to_account(id, ids~)
  guard eff is [SaveDoc(r2, _)] else { fail("expected SaveDoc") }
  let { workspace: ws, io: eff, .. } = ws.save_completed(r2, id, true, ids~)
  guard eff is [Deliver(_, _, op)] else { fail("expected Deliver") }

  // Server responds with RevisionConflict -> triggers FetchRemote
  let { workspace: ws, io: eff, .. } = ws.delivery_completed(
    acc,
    id,
    op.id,
    RevisionConflict,
    ids~,
  )
  guard eff is [SaveDoc(r3, _), FetchRemote(a, did, _)] else {
    fail("expected the refused change to be forgotten and a read")
  }
  assert_true(a == acc && did == id)
  let { workspace: ws, .. } = ws.save_completed(r3, id, true, ids~)

  // Remote has newer version -> forks local branch into recovery Source and adopts remote on replica
  let remote = RemoteDocument::Present(
    test_rev(2.0),
    "server v2",
    test_time(300.0),
    path=None,
  )
  let { workspace: ws, io: eff, events, } = ws.remote_fetched(
    acc,
    id,
    Found(remote),
    ids~,
  )
  guard eff is [CommitFork(_, recovery, adopted)] else {
    fail("expected fork effects")
  }
  guard events is [Forked(orig_id, rec_id)] else {
    fail("expected Forked event")
  }
  assert_eq(orig_id, id)
  assert_eq(recovery.id, rec_id)
  assert_true(recovery.replica is None)
  assert_eq(recovery.text, "v1")
  assert_eq(adopted.id, id)
  assert_eq(adopted.text, "server v2")
  assert_eq(
    adopted.baseline(),
    Present(test_rev(2.0), "server v2", test_time(300.0)),
  )
  assert_eq(ws.find(id).unwrap().sync_phase(), Some(Ready))
  assert_eq(ws.find(rec_id).unwrap().text, "v1")
  assert_eq(ws.find(id).unwrap().text, "server v2")
}

///|
test "transient Unavailable retry preserves exact OperationId without redundant WAL write" {
  let ids = test_ids()
  let id = test_id("4")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id, acc, "v1", 1.0)
  let { workspace: ws, .. } = ws.edit(id, "v2", test_time(200.0))
  let { workspace: ws, io: eff, .. } = ws.autosave_elapsed(id, ids~)
  guard eff is [SaveDoc(r1, staged)] else { fail("expected WAL SaveDoc") }
  assert_true(staged.pending() is Some(_))
  let { workspace: ws, io: eff, .. } = ws.save_completed(r1, id, true, ids~)
  guard eff is [Deliver(_, _, op1)] else { fail("expected Deliver") }

  // Transient 503 / network abort keeps durable op in RetryWait (already written in WAL)
  let { workspace: ws, io: eff, .. } = ws.delivery_completed(
    acc,
    id,
    op1.id,
    Unavailable,
    ids~,
  )
  assert_eq(eff, [])
  assert_true(ws.find(id).unwrap().sync_phase() is Some(RetryWait))

  // Manual retry must reuse exact same OperationId for server idempotency
  let { workspace: ws, io: eff, .. } = ws.retry_sync(id, ids~)
  guard eff is [Deliver(_, _, op2)] else { fail("expected Deliver on retry") }
  assert_eq(op2.id, op1.id)
  assert_eq(op2.base_revision.value(), 1.0)

  // Acknowledge succeeds with retried op
  let { workspace: _, io: eff, .. } = ws.delivery_completed(
    acc,
    id,
    op2.id,
    Acknowledged(test_rev(2.0)),
    ids~,
  )
  guard eff is [SaveDoc(_, synced)] else { fail("expected SaveDoc") }
  assert_eq(synced.baseline(), Present(test_rev(2.0), "v2", test_time(200.0)))
  assert_eq(synced.pending(), None)
}

///|
test "OperationRejected (422) stages a fresh rotated OperationId in WAL before redelivery" {
  let ids = test_ids()
  let id = test_id("5")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id, acc, "v1", 1.0)
  let { workspace: ws, .. } = ws.edit(id, "v2", test_time(200.0))
  let { workspace: ws, io: eff, .. } = ws.autosave_elapsed(id, ids~)
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let { workspace: ws, io: eff, .. } = ws.save_completed(r1, id, true, ids~)
  guard eff is [Deliver(_, _, op1)] else { fail("expected Deliver") }

  let { workspace: ws, io: eff, .. } = ws.delivery_completed(
    acc,
    id,
    op1.id,
    OperationRejected,
    ids~,
  )
  guard eff is [SaveDoc(r2, staged)] else {
    fail("expected WAL SaveDoc with rotated op on 422")
  }
  assert_true(staged.pending() is Some(_))
  let { workspace: _, io: eff, .. } = ws.save_completed(r2, id, true, ids~)
  guard eff is [Deliver(_, _, op2)] else {
    fail("expected rotated Deliver after WAL commit")
  }
  assert_true(op2.id != op1.id)
  assert_eq(op2.base_revision.value(), 1.0)
}

///|
test "DocumentTooLarge (413) blocks manual retry until user edits document" {
  let ids = test_ids()
  let id = test_id("6")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id, acc, "v1", 1.0)
  let { workspace: ws, .. } = ws.edit(id, "huge payload", test_time(200.0))
  let { workspace: ws, io: eff, .. } = ws.autosave_elapsed(id, ids~)
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let { workspace: ws, io: eff, .. } = ws.save_completed(r1, id, true, ids~)
  guard eff is [Deliver(_, _, op1)] else { fail("expected Deliver") }

  let { workspace: ws, io: eff, .. } = ws.delivery_completed(
    acc,
    id,
    op1.id,
    DocumentTooLarge,
    ids~,
  )
  guard eff is [SaveDoc(r2, failed_doc)] else { fail("expected SaveDoc") }
  assert_eq(failed_doc.pending(), None)
  assert_eq(ws.find(id).unwrap().sync_phase(), Some(Paused(DocumentTooLarge)))
  let { workspace: ws, .. } = ws.save_completed(r2, id, true, ids~)

  // Manual retry_sync is a no-op while non-retryable
  let { workspace: ws, io: eff, .. } = ws.retry_sync(id, ids~)
  assert_eq(eff, [])

  // Editing shorter text clears Paused(DocumentTooLarge) and auto-delivers with a fresh op
  let { workspace: ws, .. } = ws.edit(id, "short", test_time(300.0))
  let { workspace: ws, io: eff, .. } = ws.autosave_elapsed(id, ids~)
  guard eff is [SaveDoc(r3, _)] else { fail("expected SaveDoc") }
  let { workspace: _, io: eff, .. } = ws.save_completed(r3, id, true, ids~)
  guard eff is [Deliver(_, _, op2)] else {
    fail("expected Deliver after editing shorter text")
  }
  assert_true(op2.id != op1.id)
  assert_eq(op2.content, Save("short", test_time(300.0)))
}

///|
test "in-flight edit during delivery pushes next revision after ack" {
  let ids = test_ids()
  let id = test_id("7")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id, acc, "v1", 1.0)
  let { workspace: ws, .. } = ws.edit(id, "v2", test_time(200.0))
  let { workspace: ws, io: eff, .. } = ws.autosave_elapsed(id, ids~)
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let { workspace: ws, io: eff, .. } = ws.save_completed(r1, id, true, ids~)
  guard eff is [Deliver(_, _, op1)] else { fail("expected Deliver v2") }

  // User edits to v3 while v2 is still in flight
  let { workspace: ws, .. } = ws.edit(id, "v3", test_time(300.0))
  let { workspace: ws, io: eff, .. } = ws.autosave_elapsed(id, ids~)
  guard eff is [SaveDoc(r2, _)] else { fail("expected SaveDoc v3") }
  let { workspace: ws, io: eff, .. } = ws.save_completed(r2, id, true, ids~)
  assert_eq(eff, []) // still waiting for op1

  // Ack for v2 updates baseline to rev 2 and immediately stages v3 in the same SaveDoc
  let { workspace: ws, io: eff, .. } = ws.delivery_completed(
    acc,
    id,
    op1.id,
    Acknowledged(test_rev(2.0)),
    ids~,
  )
  guard eff is [SaveDoc(r3, doc_after_ack)] else { fail("expected SaveDoc") }
  assert_eq(doc_after_ack.text, "v3")
  assert_eq(
    doc_after_ack.baseline(),
    Present(test_rev(2.0), "v2", test_time(200.0)),
  )
  assert_true(doc_after_ack.pending() is Some(_))
  let { workspace: _, io: eff, .. } = ws.save_completed(r3, id, true, ids~)
  guard eff is [Deliver(_, _, op2)] else {
    fail("expected follow-up Deliver for v3")
  }
  assert_eq(op2.base_revision.value(), 2.0)
  assert_eq(op2.content, Save("v3", test_time(300.0)))
}

///|
test "synced document deletion stays visible-disabled during WAL save, then becomes hidden Tombstone" {
  let ids = test_ids()
  let id = test_id("8")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id, acc, "to delete", 1.0)

  // Before WAL SaveDoc completes: DeletingLocal is still listed with deleting=true
  let { workspace: ws, io: eff, .. } = ws.delete(id, ids~)
  guard eff is [SaveDoc(r1, deleting_doc)] else {
    fail("expected SaveDoc for deleting synced doc")
  }
  assert_true(deleting_doc.deleting)
  assert_true(ws.is_listed(id))
  let listed = ws.visible_docs()
  assert_eq(listed.length(), 1)
  assert_true(listed[0].deleting)

  // Once WAL SaveDoc completes: transitions to hidden Tombstone and delivers Delete
  let { workspace: ws, io: eff, .. } = ws.save_completed(r1, id, true, ids~)
  guard eff is [Deliver(d_acc, d_id, op)] else {
    fail("expected Deliver(Delete) after saving tombstone")
  }
  assert_true(ws.find(id).unwrap().is_tombstone())
  assert_false(ws.is_listed(id))
  assert_eq(ws.visible_docs().length(), 0)
  assert_eq(d_acc, acc)
  assert_eq(d_id, id)
  assert_eq(op.content, Delete)
  assert_eq(op.base_revision.value(), 1.0)

  // Editing while tombstone is ignored
  let { workspace: ws, io: edit_eff, .. } = ws.edit(
    id,
    "nope",
    test_time(500.0),
  )
  assert_eq(edit_eff, [])

  // Ack for Delete triggers local IndexedDB DeleteDoc
  let { workspace: ws, io: eff, .. } = ws.delivery_completed(
    acc,
    id,
    op.id,
    Acknowledged(test_rev(2.0)),
    ids~,
  )
  guard eff is [DeleteDoc(del_req, del_id, _)] else {
    fail("expected DeleteDoc after Delete ack")
  }
  assert_eq(del_id, id)
  let ws = ws.delete_completed(del_req, id, true, ids~).workspace
  assert_eq(ws.find(id), None)
}

///|
test "local Source delete stays listed with deleting=true until DeleteDoc completes, and restores on failure" {
  let ids = test_ids()
  let id = test_id("9")
  let { workspace: ws, io: eff, .. } = Workspace::empty()
    .import_doc(id, "local", test_time(100.0), ids~)
    .unwrap()
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let { workspace: ws, .. } = ws.save_completed(r1, id, true, ids~)

  let { workspace: ws, io: eff, .. } = ws.delete(id, ids~)
  guard eff is [DeleteDoc(del_req, _, _)] else { fail("expected DeleteDoc") }
  assert_true(ws.is_listed(id))
  let rows = ws.visible_docs()
  assert_eq(rows.length(), 1)
  assert_true(rows[0].deleting)

  let ws = ws.delete_completed(del_req, id, false, ids~).workspace
  let doc = ws.find(id).unwrap()
  assert_false(doc.is_deleting())
  assert_eq(doc.save_state(), Saved)
  assert_eq(ws.local_durability(), Durable)
}

///|
test "load_storage preserves SignedIn session and stages replica sync via WAL" {
  let ids = test_ids()
  let acct = test_account("user-1")
  let id = test_id("9")
  let { workspace: ws, .. } = Workspace::empty().account_resolved(
    Resolved(acct, "Writer"),
    ids~,
  )
  let stored = [
    StoredDoc::of_account(id, acct, "Offline draft", test_time(100.0)),
  ]
  let { workspace: ws, io: eff, .. } = ws.load_storage(stored, ids~)
  assert_eq(ws.session, SignedIn(acct, "Writer"))
  assert_true(ws.find(id) is Some(_))
  guard eff is [SaveDoc(r1, staged)] else { fail("expected WAL SaveDoc") }
  assert_true(staged.pending() is Some(_))
  let { workspace: _, io: eff2, .. } = ws.save_completed(r1, id, true, ids~)
  assert_true(eff2 is [Deliver(_, _, _)])
}

///|
test "exact revert to saved_text clears Dirty without extra save and stale seq is ignored" {
  let ids = test_ids()
  let id = test_id("a")
  let { workspace: ws, .. } = Workspace::empty()
    .create_doc(id, "Saved body", test_time(200.0))
    .unwrap()
  let seq1 = ws.find(id).unwrap().edit_seq
  let { workspace: ws, io: eff, .. } = ws.autosave_elapsed(id, seq=seq1, ids~)
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let { workspace: ws, .. } = ws.save_completed(r1, id, true, ids~)
  assert_eq(ws.local_durability(), Durable)
  let { workspace: ws, io: eff2, .. } = ws.edit(
    id,
    "Saved body!",
    test_time(300.0),
  )
  assert_true(eff2 is [ScheduleAutosave(did, _)] && did == id)
  let seq2 = ws.find(id).unwrap().edit_seq
  let { workspace: ws_stale, io: eff_stale, .. } = ws.autosave_elapsed(
    id,
    seq=seq1,
    ids~,
  )
  assert_eq(eff_stale, [])
  assert_eq(ws_stale, ws)
  let { workspace: ws, io: eff3, .. } = ws.edit(
    id,
    "Saved body",
    test_time(400.0),
  )
  guard eff3 is [ScheduleAutosave(_, seq3)] else { fail("expected a timer") }
  assert_true(ws.find(id).unwrap().save_state() is Saved)
  assert_eq(ws.local_durability(), Durable)
  for seq in [seq2, seq3] {
    assert_eq(ws.autosave_elapsed(id, seq~, ids~).io, [])
  }
}

///|
test "replica delete persistence failure restores Live lifecycle" {
  let ids = test_ids()
  let acct = test_account("user-1")
  let id = test_id("b")
  let { workspace: ws, .. } = Workspace::empty().account_resolved(
    Resolved(acct, "Writer"),
    ids~,
  )
  let stored = [
    StoredDoc::of_account(
      id,
      acct,
      "Synced body",
      test_time(100.0),
      baseline=Present(test_rev(1.0), "Synced body", test_time(100.0)),
    ),
  ]
  let { workspace: ws, .. } = ws.load_storage(stored, ids~)
  let { workspace: ws, io: del_eff, .. } = ws.delete(id, ids~)
  guard del_eff is [SaveDoc(r1, _)] else {
    fail("expected SaveDoc for replica delete")
  }
  let { workspace: ws, events: fail_eff, .. } = ws.save_completed(
    r1,
    id,
    false,
    ids~,
  )
  assert_eq(fail_eff, [DeleteSaveFailed(id)])
  assert_true(
    ws.find(id) is Some({ deleting: false, .. } as doc) &&
    doc.save_state() is Saved,
  )
}

///|
test "AccountChanged (401) resets session to Checking and preserves local edits" {
  let ids = test_ids()
  let id = test_id("a")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id, acc, "v1", 1.0)
  let { workspace: ws, .. } = ws.edit(id, "local draft", test_time(200.0))
  let { workspace: ws, io: eff, .. } = ws.autosave_elapsed(id, ids~)
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let { workspace: ws, io: eff, .. } = ws.save_completed(r1, id, true, ids~)
  guard eff is [Deliver(_, _, op)] else { fail("expected Deliver") }

  // Stale op_id is ignored
  let { workspace: ws_ignored, io: eff_ignored, .. } = ws.delivery_completed(
    acc,
    id,
    (ids.operation_id)(),
    AccountChanged,
    ids~,
  )
  assert_eq(eff_ignored, [])
  assert_eq(ws_ignored.session, SignedIn(acc, "Alice"))

  // Matching op_id triggers AccountChanged -> Checking + SaveDoc + ResolveAccount
  let { workspace: ws, io: eff, .. } = ws.delivery_completed(
    acc,
    id,
    op.id,
    AccountChanged,
    ids~,
  )
  assert_true(eff is [SaveDoc(_, _), ResolveAccount])
  assert_eq(ws.session, Checking)
  assert_eq(ws.find(id).unwrap().text, "local draft")
}

///|
test "remote_fetched handles clean update, remote deletion, convergence, and edit-to-diverged" {
  let ids = test_ids()
  let id = test_id("b")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id, acc, "v1", 1.0)

  // 1. Clean local + remote present -> UpdateAvailable
  let remote_v2 = RemoteDocument::Present(
    test_rev(2.0),
    "v2",
    test_time(200.0),
    path=None,
  )
  let { workspace: ws, io: eff, .. } = ws.remote_fetched(
    acc,
    id,
    Found(remote_v2),
    ids~,
  )
  assert_eq(eff, [])
  assert_eq(ws.find(id).unwrap().sync_phase(), Some(UpdateAvailable(remote_v2)))

  // 2. Editing while UpdateAvailable promotes to Diverged, undoing takes it back
  let { workspace: undone, .. } = ws.edit(id, "local v2", test_time(250.0)).workspace.edit(
    id,
    "v1",
    test_time(260.0),
  )
  assert_eq(
    undone.find(id).unwrap().sync_phase(),
    Some(UpdateAvailable(remote_v2)),
  )
  let { workspace: ws, .. } = ws.edit(id, "local v2", test_time(250.0))
  assert_eq(ws.find(id).unwrap().sync_phase(), Some(Diverged(remote_v2)))

  // 3. Remote text identical to local text converges directly to Ready + updated baseline
  let remote_same = RemoteDocument::Present(
    test_rev(3.0),
    "local v2",
    test_time(300.0),
    path=None,
  )
  let { workspace: ws, .. } = ws.remote_fetched(
    acc,
    id,
    Found(remote_same),
    ids~,
  )
  let { workspace: ws, io, .. } = ws.autosave_elapsed(id, ids~).stored(ids~)
  assert_eq(io, [])
  let doc = ws.find(id).unwrap()
  assert_eq(
    doc.baseline(),
    Present(test_rev(3.0), "local v2", test_time(300.0)),
  )
  assert_eq(doc.sync_phase(), Some(Ready))

  // 4. Remote Deleted while clean -> UpdateAvailable(Deleted) -> accept_remote deletes locally
  let { workspace: ws, io: eff, .. } = ws.remote_fetched(
    acc,
    id,
    Found(Deleted(test_rev(4.0))),
    ids~,
  )
  assert_eq(eff, [])
  assert_eq(
    ws.find(id).unwrap().sync_phase(),
    Some(UpdateAvailable(Deleted(test_rev(4.0)))),
  )
  let { workspace: ws, io: eff, .. } = ws.accept_remote(id, ids~)
  guard eff is [DeleteDoc(request, del_id, _)] else {
    fail("expected DeleteDoc")
  }
  assert_eq(del_id, id)
  // If it cannot be removed, it is still there to be accepted, and is not sent.
  let { workspace: ws, io: eff, .. } = ws.delete_completed(
    request,
    id,
    false,
    ids~,
  )
  assert_eq(eff, [])
  assert_eq(
    ws.find(id).unwrap().sync_phase(),
    Some(UpdateAvailable(Deleted(test_rev(4.0)))),
  )
}

///|
test "discovery fetches newer revisions, logout hides account docs, and sign-out failure is retryable" {
  let ids = test_ids()
  let id_local = test_id("c")
  let id_synced = test_id("d")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id_synced, acc, "synced", 1.0)
  let { workspace: ws, io: eff, .. } = ws
    .import_doc(id_local, "local only", test_time(50.0), ids~)
    .unwrap()
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let { workspace: ws, .. } = ws.save_completed(r1, id_local, true, ids~)

  // Discovery reports rev 2 for id_synced -> emits FetchRemote
  let { workspace: ws, io: eff, .. } = ws.discovery_completed(
    acc,
    Discovered([
      Present(
        id_synced,
        test_rev(2.0),
        "synced v2",
        test_time(400.0),
        path=None,
      ),
    ]),
    ids~,
  )
  assert_eq(ws.catalog_status, Ready)
  assert_true(eff is [FetchRemote(a, did, _)] && a == acc && did == id_synced)

  // Logout failure -> SignOutFailed -> retry succeeds -> hides account doc, keeps local doc
  let { workspace: ws, io: eff, .. } = ws.begin_logout()
  assert_eq(eff, [SignOut])
  let ws = ws.logout_completed(false)
  assert_eq(ws.session, SignOutFailed(acc, "Alice"))
  let { workspace: ws, io: eff, .. } = ws.begin_logout()
  assert_eq(eff, [SignOut])
  let ws = ws.logout_completed(true)
  assert_eq(ws.session, SignedOut)
  assert_true(ws.is_listed(id_local))
  assert_false(ws.is_listed(id_synced))
}

///|
test "save failure, stale save_completed, and dirty-during-saving re-persist" {
  let ids = test_ids()
  let id = test_id("e")
  let { workspace: ws, io: eff, .. } = Workspace::empty()
    .import_doc(id, "v1", test_time(100.0), ids~)
    .unwrap()
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }

  // Stale req_id is ignored
  let { workspace: ws, io: eff, .. } = ws.save_completed(
    r1 + 99,
    id,
    false,
    ids~,
  )
  assert_eq(eff, [])
  assert_eq(ws.find(id).unwrap().save_state(), Saving)

  // Real failure -> SaveFailed -> retry_save re-persists
  let { workspace: ws, .. } = ws.save_completed(r1, id, false, ids~)
  assert_eq(ws.find(id).unwrap().save_state(), SaveFailed)
  let { workspace: ws, io: eff, .. } = ws.retry_save(id, ids~)
  guard eff is [SaveDoc(r2, _)] else { fail("expected SaveDoc on retry_save") }

  // An edit during a write is stored after it, once the typing stops
  let { workspace: ws, .. } = ws.edit(id, "v2", test_time(200.0))
  let { workspace: ws, io: eff, .. } = ws.autosave_elapsed(id, ids~)
  assert_eq(eff, [])
  let { workspace: ws, io: eff, .. } = ws.save_completed(r2, id, true, ids~)
  guard eff is [SaveDoc(r3, doc)] else {
    fail("expected immediate SaveDoc for dirty edit during save")
  }
  assert_eq(doc.text, "v2")
  let { workspace: ws, .. } = ws.save_completed(r3, id, true, ids~)
  assert_eq(ws.local_durability(), Durable)
}

///|
test "remote_fetched Tombstone removes remote-only document from catalog" {
  let ids = test_ids()
  let acc = test_account("acct-1")
  let id = test_id("9")
  let { workspace: ws, .. } = Workspace::empty().account_resolved(
    Resolved(acc, "Alice"),
    ids~,
  )
  let { workspace: ws, .. } = ws.discovery_completed(
    acc,
    Discovered([
      Present(id, test_rev(1.0), "Preview", test_time(100.0), path=None),
    ]),
    ids~,
  )
  assert_true(ws.is_listed(id))
  let { workspace: ws, .. } = ws.open_remote(id)
  let { workspace: ws, .. } = ws.remote_fetched(
    acc,
    id,
    Found(Deleted(test_rev(2.0))),
    ids~,
  )
  assert_eq(ws.remote_open, Idle)
  assert_eq(ws.is_listed(id), false)
}

///|
test "discovery_completed with newer rev cancels in-flight opening_commit and refetches" {
  let ids = test_ids()
  let acc = test_account("acct-1")
  let id = test_id("a")
  let { workspace: ws, .. } = Workspace::empty().account_resolved(
    Resolved(acc, "Alice"),
    ids~,
  )
  let { workspace: ws, .. } = ws.discovery_completed(
    acc,
    Discovered([
      Present(id, test_rev(1.0), "Journal 1", test_time(100.0), path=None),
    ]),
    ids~,
  )
  let { workspace: ws, .. } = ws.open_remote(id)
  let { workspace: ws, io: effs, .. } = ws.remote_fetched(
    acc,
    id,
    Found(Present(test_rev(1.0), "Journal 1", test_time(100.0), path=None)),
    ids~,
  )
  assert_true(
    ws.remote_open is Committing({ id: opening, .. }, _) && opening == id,
  )
  assert_true(effs.iter().any(e => e is SaveDoc(_, _)))
  // Newer revision arrives while SaveDoc is still in flight
  let { workspace: ws, io: effs, .. } = ws.discovery_completed(
    acc,
    Discovered([
      Present(id, test_rev(2.0), "Journal 2", test_time(200.0), path=None),
    ]),
    ids~,
  )
  assert_eq(ws.remote_open, Fetching(id))
  assert_eq(ws.find(id), None)
  assert_true(effs.iter().any(e => e is FetchRemote(_, fid, _) && fid == id))
}

///|
test "account transitions and open_remote clean up uncommitted Committing docs" {
  let ids = test_ids()
  let acc1 = test_account("acct-1")
  let acc2 = test_account("acct-2")
  let id1 = test_id("c")
  let id2 = test_id("d")
  let { workspace: ws, .. } = Workspace::empty().account_resolved(
    Resolved(acc1, "Alice"),
    ids~,
  )
  let { workspace: ws, .. } = ws.discovery_completed(
    acc1,
    Discovered([
      Present(id1, test_rev(1.0), "One", test_time(100.0), path=None),
      Present(id2, test_rev(1.0), "Two", test_time(200.0), path=None),
    ]),
    ids~,
  )
  let { workspace: ws, .. } = ws.open_remote(id1)
  let { workspace: committing, .. } = ws.remote_fetched(
    acc1,
    id1,
    Found(Present(test_rev(1.0), "One", test_time(100.0), path=None)),
    ids~,
  )
  assert_true(committing.remote_open is Committing({ id, .. }, _) && id == id1)

  // Switching to another remote doc cleans up the previous uncommitted doc.
  let { workspace: switched, .. } = committing.open_remote(id2)
  assert_eq(switched.remote_open, Fetching(id2))
  assert_eq(switched.find(id1), None)

  // SignedOut cleans up the uncommitted doc.
  let { workspace: signed_out, .. } = committing.account_resolved(
    SignedOut,
    ids~,
  )
  assert_eq(signed_out.remote_open, Idle)
  assert_eq(signed_out.find(id1), None)

  // Resolving a different account cleans up the uncommitted doc.
  let { workspace: other_acc, .. } = committing.account_resolved(
    Resolved(acc2, "Bob"),
    ids~,
  )
  assert_eq(other_acc.remote_open, Idle)
  assert_eq(other_acc.find(id1), None)

  // Logging out cleans up the uncommitted doc.
  let { workspace: logging_out, .. } = committing.begin_logout()
  let logged_out = logging_out.logout_completed(true)
  assert_eq(logged_out.remote_open, Idle)
  assert_eq(logged_out.find(id1), None)
}

///|
test "WAL durability preserves exact OperationId across browser restart for both Save and Delete" {
  let ids = test_ids()
  let id = test_id("c")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id, acc, "v1", 1.0)

  // Edit -> autosave stages op1 in SaveDoc -> save_completed delivers op1
  let { workspace: ws, .. } = ws.edit(id, "v2", test_time(200.0))
  let { workspace: ws, io: eff, .. } = ws.autosave_elapsed(id, ids~)
  guard eff is [SaveDoc(r1, staged_doc)] else { fail("expected WAL SaveDoc") }
  let key = doc_storage_key(staged_doc)
  let raw = encode_doc(staged_doc)
  let { workspace: _, io: eff, .. } = ws.save_completed(r1, id, true, ids~)
  guard eff is [Deliver(_, _, op1)] else { fail("expected Deliver") }
  assert_true(raw.contains(op1.id.value()))

  // Simulated browser restart after lost response: reloads exact op1 and redelivers
  guard decode_storage_entry(key, raw) is Some(reloaded) else {
    fail("expected reloaded replica")
  }
  let { workspace: booted, .. } = Workspace::empty().load_storage(
    [reloaded],
    ids~,
  )
  let { workspace: _, io: boot_eff, .. } = booted.account_resolved(
    Resolved(acc, "Alice"),
    ids~,
  )
  guard boot_eff is [Discover(_), Deliver(_, _, op2)] else {
    fail("expected Discover + Deliver with preserved op_id on reload")
  }
  assert_eq(op2.id, op1.id)

  // Delete -> WAL SaveDoc writes deleting + Delete op -> restart keeps hidden Tombstone and reuses Delete op_id
  let { workspace: ws_del, io: del_eff, .. } = setup_synced_doc(
    id, acc, "v1", 1.0,
  ).delete(id, ids~)
  guard del_eff is [SaveDoc(rd, del_staged)] else {
    fail("expected WAL SaveDoc for delete")
  }
  let del_raw = encode_doc(del_staged)
  let { workspace: _, io: del_deliver, .. } = ws_del.save_completed(
    rd,
    id,
    true,
    ids~,
  )
  guard del_deliver is [Deliver(_, _, del_op1)] else {
    fail("expected Deliver(Delete)")
  }
  guard decode_storage_entry(key, del_raw) is Some(del_reloaded) else {
    fail("expected reloaded tombstone")
  }
  assert_true(del_reloaded.deleting)
  let { workspace: del_booted, .. } = Workspace::empty().load_storage(
    [del_reloaded],
    ids~,
  )
  assert_false(del_booted.is_listed(id))
  let { workspace: _, io: del_boot_eff, .. } = del_booted.account_resolved(
    Resolved(acc, "Alice"),
    ids~,
  )
  guard del_boot_eff is [Discover(_), Deliver(_, _, del_op2)] else {
    fail("expected Discover + Deliver(Delete) with preserved op_id on reload")
  }
  assert_eq(del_op2.id, del_op1.id)
  assert_eq(del_op2.content, Delete)
}

///|
test "acknowledged delete and accepted remote deletion remove stale remote_catalog entries" {
  let ids = test_ids()
  let acc = test_account("acct-1")
  let id1 = test_id("e")
  let id2 = test_id("f")

  // 1. Local delete of a discovered synced doc clears remote_catalog upon server ack.
  let ws = setup_synced_doc(id1, acc, "hello", 1.0)
  let { workspace: ws, .. } = ws.discovery_completed(
    acc,
    Discovered([
      Present(id1, test_rev(1.0), "hello", test_time(100.0), path=None),
    ]),
    ids~,
  )
  let { workspace: ws, io: eff, .. } = ws.delete(id1, ids~)
  guard eff is [SaveDoc(req_save, _)] else { fail("expected WAL SaveDoc") }
  let { workspace: ws, io: eff, .. } = ws.save_completed(
    req_save,
    id1,
    true,
    ids~,
  )
  guard eff is [Deliver(_, _, op)] else { fail("expected Deliver(Delete)") }
  let { workspace: ws, io: eff, .. } = ws.delivery_completed(
    acc,
    id1,
    op.id,
    Acknowledged(test_rev(2.0)),
    ids~,
  )
  guard eff is [DeleteDoc(req_del, _, _)] else { fail("expected DeleteDoc") }
  let ws = ws.delete_completed(req_del, id1, true, ids~).workspace
  assert_false(ws.is_listed(id1))
  assert_false(ws.is_remote_only(id1))
  assert_true(ws.visible_docs().is_empty())

  // 2. Accepting a remote deletion also clears any stale Present catalog entry.
  let ws2 = setup_synced_doc(id2, acc, "world", 1.0)
  let { workspace: ws2, .. } = ws2.discovery_completed(
    acc,
    Discovered([
      Present(id2, test_rev(1.0), "world", test_time(100.0), path=None),
    ]),
    ids~,
  )
  let { workspace: ws2, .. } = ws2.remote_fetched(
    acc,
    id2,
    Found(Deleted(test_rev(2.0))),
    ids~,
  )
  let { workspace: ws2, io: eff, .. } = ws2.accept_remote(id2, ids~)
  guard eff is [DeleteDoc(req_del2, _, _)] else { fail("expected DeleteDoc") }
  let ws2 = ws2.delete_completed(req_del2, id2, true, ids~).workspace
  assert_false(ws2.is_listed(id2))
  assert_false(ws2.is_remote_only(id2))
  assert_true(ws2.visible_docs().is_empty())
}

///|
test "editing at MAX_SAFE_INTEGER - 1 saves once and delivers" {
  let id = test_id("a")
  let acc = test_account("user-1")
  let ids = test_ids()
  let ws = setup_synced_doc(id, acc, "v1", 9007199254740990.0)
  let { workspace: ws, .. } = ws.edit(id, "v2", test_time(200.0))
  let { workspace: ws, io, .. } = ws.autosave_elapsed(id, ids~)
  guard io is [SaveDoc(req_id, _)] else { abort("expected single SaveDoc") }
  let { workspace: ws, io: after_save, .. } = ws.save_completed(
    req_id,
    id,
    true,
    ids~,
  )
  guard after_save is [Deliver(d_acc, d_id, op)] && d_acc == acc && d_id == id else {
    abort("expected Deliver at rev 9007199254740990")
  }
  assert_eq(op.base_revision.value(), 9007199254740990.0)
  assert_true(ws.find(id).bind(d => d.sync_phase()) is Some(Sending))
}

///|
test "editing at MAX_SAFE_INTEGER pauses sync once without save loop" {
  let id = test_id("b")
  let acc = test_account("user-1")
  let ids = test_ids()
  let ws = setup_synced_doc(id, acc, "v1", 9007199254740991.0)
  let { workspace: ws, .. } = ws.edit(id, "v2", test_time(200.0))
  let { workspace: ws, io, .. } = ws.autosave_elapsed(id, ids~)
  guard io is [SaveDoc(req_id, _)] else { abort("expected single SaveDoc") }
  let { workspace: ws, io: after_save, .. } = ws.save_completed(
    req_id,
    id,
    true,
    ids~,
  )
  assert_eq(after_save, [])
  assert_eq(
    ws.find(id).bind(d => d.sync_phase()),
    Some(Paused(RevisionLimitReached)),
  )
  // Subsequent edits keep sync paused rather than resetting to Ready
  let { workspace: ws, .. } = ws.edit(id, "v3", test_time(300.0))
  assert_eq(
    ws.find(id).bind(d => d.sync_phase()),
    Some(Paused(RevisionLimitReached)),
  )
  let { workspace: ws, io: io2, .. } = ws.autosave_elapsed(id, ids~)
  guard io2 is [SaveDoc(req2, _)] else { abort("expected single SaveDoc") }
  let { io: after_save2, .. } = ws.save_completed(req2, id, true, ids~)
  assert_eq(after_save2, [])
}

///|
test "atomic CommitFork completion and failure rollback" {
  let ids = test_ids()
  let id = test_id("c")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id, acc, "v1", 1.0)
  let { workspace: ws, .. } = ws.edit(id, "local edit", test_time(200.0))
  let { workspace: ws, io, .. } = ws.autosave_elapsed(id, ids~)
  guard io is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let { workspace: ws, io, .. } = ws.save_completed(r1, id, true, ids~)
  guard io is [Deliver(_, _, op)] else { fail("expected Deliver") }
  let { workspace: ws, .. } = ws
    .delivery_completed(acc, id, op.id, RevisionConflict, ids~)
    .stored(ids~)
  let remote = RemoteDocument::Present(
    test_rev(2.0),
    "server v2",
    test_time(300.0),
    path=None,
  )
  let { workspace: ws_forked, io, events, } = ws.remote_fetched(
    acc,
    id,
    Found(remote),
    ids~,
  )
  guard io is [CommitFork(fork_req, recovery, adopted)] else {
    fail("expected single CommitFork")
  }
  guard events is [Forked(orig_id, rec_id)] &&
    orig_id == id &&
    rec_id == recovery.id else {
    fail("expected Forked event")
  }
  assert_eq(adopted.id, id)
  // On atomic failure, both docs become SaveFailed so neither is claimed Saved
  let { workspace: ws_failed, io: fail_io, .. } = ws_forked.fork_committed(
    fork_req,
    id,
    rec_id,
    false,
    ids~,
  )
  assert_eq(fail_io, [])
  assert_eq(ws_failed.find(rec_id).unwrap().save_state(), SaveFailed)
  assert_eq(ws_failed.find(id).unwrap().save_state(), SaveFailed)
  // On atomic success, both docs become Saved
  let { workspace: ws_ok, io: ok_io, .. } = ws_forked.fork_committed(
    fork_req,
    id,
    rec_id,
    true,
    ids~,
  )
  assert_eq(ok_io, [])
  assert_eq(ws_ok.find(rec_id).unwrap().save_state(), Saved)
  assert_eq(ws_ok.find(id).unwrap().save_state(), Saved)
}

///|
test "loading unsynced doc at MAX_SAFE_INTEGER computes Paused(RevisionLimitReached)" {
  let id = test_id("d")
  let acc = test_account("user-1")
  let ids = test_ids()
  let ws = setup_synced_doc(id, acc, "v1", 9007199254740991.0)
  let { workspace: ws, .. } = ws.edit(id, "v2", test_time(200.0))
  let { workspace: ws, io, .. } = ws.autosave_elapsed(id, ids~)
  guard io is [SaveDoc(req_id, saved_doc)] else { fail("expected SaveDoc") }
  let { workspace: _, io: after_save, .. } = ws.save_completed(
    req_id,
    id,
    true,
    ids~,
  )
  assert_eq(after_save, [])
  guard decode_storage_entry(doc_storage_key(saved_doc), encode_doc(saved_doc))
    is Some(reloaded) else {
    fail("expected decoded doc")
  }
  assert_eq(
    Doc::from_stored(reloaded).sync_phase(),
    Some(Paused(RevisionLimitReached)),
  )
}

///|
test "failed CommitFork preserves atomicity across flush_all, retry_save, autosave, and edits until commit succeeds" {
  let ids = test_ids()
  let id = test_id("f")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id, acc, "v1", 1.0)
  let { workspace: ws, .. } = ws.edit(id, "local edit", test_time(200.0))
  let { workspace: ws, io, .. } = ws.autosave_elapsed(id, ids~)
  guard io is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let { workspace: ws, io, .. } = ws.save_completed(r1, id, true, ids~)
  guard io is [Deliver(_, _, op)] else { fail("expected Deliver") }
  let { workspace: ws, .. } = ws
    .delivery_completed(acc, id, op.id, RevisionConflict, ids~)
    .stored(ids~)
  let remote = RemoteDocument::Present(
    test_rev(2.0),
    "server v2",
    test_time(300.0),
    path=None,
  )
  let { workspace: ws_forked, io, events, } = ws.remote_fetched(
    acc,
    id,
    Found(remote),
    ids~,
  )
  guard io is [CommitFork(req1, _, _)] else {
    fail("expected initial CommitFork")
  }
  guard events is [Forked(_, rec_id)] else { fail("expected Forked") }

  // 1. Initial CommitFork fails -> both docs SaveFailed, fork pair retained
  let { workspace: ws_failed, io: fail_io, .. } = ws_forked.fork_committed(
    req1,
    id,
    rec_id,
    false,
    ids~,
  )
  assert_eq(fail_io, [])
  assert_eq(ws_failed.find(rec_id).unwrap().save_state(), SaveFailed)
  assert_eq(ws_failed.find(id).unwrap().save_state(), SaveFailed)

  // 2. flush_all emits exactly ONE CommitFork (never two independent SaveDocs)
  let { workspace: ws_flushed, io: flush_io, .. } = ws_failed.flush_all(ids~)
  guard flush_io is [CommitFork(req2, f_rec, f_orig)] else {
    fail("expected single CommitFork from flush_all")
  }
  assert_eq(f_rec.id, rec_id)
  assert_eq(f_rec.text, "local edit")
  assert_eq(f_orig.id, id)
  assert_eq(f_orig.text, "server v2")

  // Stale ForkCommitted(req1, true) while req2 is in flight is ignored
  let { workspace: ws_stale, io: stale_io, .. } = ws_flushed.fork_committed(
    req1,
    id,
    rec_id,
    true,
    ids~,
  )
  assert_eq(stale_io, [])
  assert_eq(ws_stale.find(id).unwrap().save_state(), Saving)

  // 3. retry_save from EITHER original_id or recovery_id emits CommitFork
  let { workspace: ws_failed2, .. } = ws_flushed.fork_committed(
    req2,
    id,
    rec_id,
    false,
    ids~,
  )
  let { io: retry_orig_io, .. } = ws_failed2.retry_save(id, ids~)
  guard retry_orig_io is [CommitFork(_, ro_rec, ro_orig)] else {
    fail("expected CommitFork from retry_save(original_id)")
  }
  assert_eq(ro_rec.id, rec_id)
  assert_eq(ro_orig.id, id)
  let { workspace: ws_retried, io: retry_rec_io, .. } = ws_failed2.retry_save(
    rec_id,
    ids~,
  )
  guard retry_rec_io is [CommitFork(req3, rr_rec, rr_orig)] else {
    fail("expected CommitFork from retry_save(recovery_id)")
  }
  assert_eq(rr_rec.id, rec_id)
  assert_eq(rr_orig.id, id)

  // 4. Edit recovery_doc while CommitFork(req3) is in flight, then fail -> edit preserved & next flush commits pair with new text
  let { workspace: ws_edited_inflight, .. } = ws_retried.edit(
    rec_id,
    "local edit + more",
    test_time(400.0),
  )
  let { workspace: ws_after_fail, .. } = ws_edited_inflight.fork_committed(
    req3,
    id,
    rec_id,
    false,
    ids~,
  )
  assert_eq(ws_after_fail.find(rec_id).unwrap().text, "local edit + more")
  assert_eq(ws_after_fail.find(rec_id).unwrap().save_state(), Dirty)
  // The edit has not been tried yet, and it is written together with the original.
  assert_eq(ws_after_fail.find(id).unwrap().save_state(), Dirty)

  // autosave_elapsed on recovery_id also emits CommitFork with the updated text
  let { workspace: ws_autosaved, io: auto_io, .. } = ws_after_fail.autosave_elapsed(
    rec_id,
    ids~,
  )
  guard auto_io is [CommitFork(req4, a_rec, a_orig)] else {
    fail("expected CommitFork from autosave_elapsed")
  }
  assert_eq(a_rec.text, "local edit + more")
  assert_eq(a_orig.text, "server v2")

  // 5. Edit recovery_doc again while req4 is in flight, then req4 SUCCEEDS ->
  //    fork pair is cleared, original is Saved, and the new recovery edit is an ordinary write
  let { workspace: ws_edited_before_ok, .. } = ws_autosaved.edit(
    rec_id,
    "local edit + final",
    test_time(500.0),
  )
  let { workspace: ws_committed, io: commit_io, .. } = ws_edited_before_ok.fork_committed(
    req4,
    id,
    rec_id,
    true,
    ids~,
  )
  assert_eq(ws_committed.find(id).unwrap().save_state(), Saved)
  assert_eq(commit_io, [])
  let { workspace: ws_committed, io: commit_io, .. } = ws_committed.autosave_elapsed(
    rec_id,
    ids~,
  )
  guard commit_io is [SaveDoc(req5, resaved_rec)] else {
    fail(
      "expected single SaveDoc for in-flight recovery edit after CommitFork succeeded",
    )
  }
  assert_eq(resaved_rec.id, rec_id)
  assert_eq(resaved_rec.text, "local edit + final")
  let { workspace: ws_done, .. } = ws_committed.save_completed(
    req5,
    rec_id,
    true,
    ids~,
  )
  assert_eq(ws_done.local_durability(), Durable)

  // 6. After CommitFork succeeded, editing original_id uses normal SaveDoc (fork pair released)
  let { workspace: ws_post, .. } = ws_done.edit(
    id,
    "server v2 + next",
    test_time(600.0),
  )
  let { io: post_io, .. } = ws_post.autosave_elapsed(id, ids~)
  assert_true(post_io is [SaveDoc(_, _)])
}

///|
test "create_doc and import_doc ignore duplicate IDs across local, staging, tombstone, and remote-only states" {
  let ids = test_ids()
  let acc = test_account("acct-1")
  let id_local = test_id("1")
  let id_staging = test_id("2")
  let id_tombstone = test_id("3")
  let id_remote = test_id("4")
  let t1 = test_time(1000.0)
  let t2 = test_time(2000.0)
  let rev1 = test_rev(1.0)

  let { workspace: ws, .. } = Workspace::empty().account_resolved(
    Resolved(acc, "Alice"),
    ids~,
  )

  // 1. Saved local doc cannot be overwritten by create_doc or import_doc
  let { workspace: ws, io: eff, .. } = ws
    .import_doc(id_local, "saved text", t1, ids~)
    .unwrap()
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let { workspace: ws, .. } = ws.save_completed(r1, id_local, true, ids~)
  assert_eq(ws.create_doc(id_local, "clobbered", t2), None)
  assert_eq(ws.import_doc(id_local, "clobbered", t2, ids~), None)
  assert_eq(ws.find(id_local).map(d => d.text), Some("saved text"))

  // 2. Replica in WAL Staging cannot have its replica metadata clobbered
  let { workspace: ws, .. } = ws.load_storage(
    [
      StoredDoc::of_account(
        id_staging,
        acc,
        "staging text",
        t1,
        baseline=Present(rev1, "staging text", t1),
      ),
    ],
    ids~,
  )
  let { workspace: ws, .. } = ws.edit(id_staging, "staging edited", t2)
  let { workspace: ws, .. } = ws.autosave_elapsed(id_staging, ids~)
  assert_true(ws.find(id_staging).bind(d => d.sync_phase()) is Some(Sending))
  assert_eq(ws.create_doc(id_staging, "clobbered", t2), None)
  assert_eq(ws.import_doc(id_staging, "clobbered", t2, ids~), None)
  assert_true(ws.find(id_staging).bind(d => d.sync_phase()) is Some(Sending))

  // 3. Tombstone cannot be resurrected by create_doc or import_doc
  let { workspace: ws, .. } = ws.load_storage(
    [
      StoredDoc::of_account(
        id_tombstone,
        acc,
        "to delete",
        t1,
        baseline=Present(rev1, "to delete", t1),
      ),
    ],
    ids~,
  )
  let { workspace: ws, io: del_io, .. } = ws.delete(id_tombstone, ids~)
  guard del_io is [SaveDoc(r_del, _)] else {
    fail("expected tombstone SaveDoc")
  }
  let { workspace: ws, .. } = ws.save_completed(r_del, id_tombstone, true, ids~)
  assert_true(ws.find(id_tombstone).map_or(false, d => d.is_tombstone()))
  assert_eq(ws.create_doc(id_tombstone, "resurrected", t2), None)
  assert_eq(ws.import_doc(id_tombstone, "resurrected", t2, ids~), None)
  assert_true(ws.find(id_tombstone).map_or(false, d => d.is_tombstone()))

  // 4. Remote-only doc in catalog cannot be shadowed by create_doc or import_doc
  let entry = RemoteEntry::Present(id_remote, rev1, "Remote", t1, path=None)
  let { workspace: ws, .. } = ws.discovery_completed(
    acc,
    Discovered([entry]),
    ids~,
  )
  assert_true(ws.is_remote_only(id_remote))
  assert_eq(ws.create_doc(id_remote, "shadow", t2), None)
  assert_eq(ws.import_doc(id_remote, "shadow", t2, ids~), None)
  assert_true(ws.is_remote_only(id_remote))
}

///|
test "undoing while the edit is being stored stores the undone text again" {
  let ids = test_ids()
  let id = test_id("9")
  let ws = setup_synced_doc(id, test_account("user-1"), "v1", 1.0)
  let { workspace: ws, .. } = ws.edit(id, "v2", test_time(200.0))
  let { workspace: ws, io, .. } = ws.autosave_elapsed(id, ids~)
  guard io is [SaveDoc(request, _)] else { fail("expected a local write") }
  let { workspace: ws, .. } = ws.edit(id, "v1", test_time(300.0))
  let { workspace: ws, .. } = ws.save_completed(request, id, true, ids~)
  let { io, .. } = ws.autosave_elapsed(id, ids~)
  assert_true(io is [SaveDoc(_, { text: "v1", .. })])
}

///|
test "a text counts as saved only if the last write that finished had it" {
  let ids = test_ids()
  let id = test_id("9")
  let start = setup_synced_doc(id, test_account("user-1"), "v1", 1.0)
  let { workspace: ws, .. } = start.edit(id, "v2", test_time(200.0))
  let { workspace: storing, io, .. } = ws.autosave_elapsed(id, ids~)
  guard io is [SaveDoc(first, _)] else { fail("expected a local write") }
  // Writes of one document never overlap.
  let { workspace: ws, .. } = storing.edit(id, "v3", test_time(300.0))
  let { workspace: ws, io, .. } = ws.autosave_elapsed(id, ids~)
  assert_eq(io, [])
  let { workspace: ws, io, .. } = ws.save_completed(first, id, true, ids~)
  guard io is [SaveDoc(second, _), ..] else { fail("expected a write") }
  let { workspace: ws, .. } = ws.save_completed(second, id, false, ids~)
  assert_true(ws.find(id).unwrap().save_state() is SaveFailed)
  let { workspace: ws, .. } = ws.edit(id, "v1", test_time(400.0))
  assert_true(ws.find(id).unwrap().save_state() is Dirty)
  let { workspace: ws, .. } = ws.edit(id, "v2", test_time(500.0))
  assert_true(ws.find(id).unwrap().save_state() is Saved)
}
