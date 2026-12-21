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
  let (ws, _) = Workspace::empty().account_resolved(Resolved(acc, "Alice"))
  let (ws, eff) = ws.import_doc(id, text, test_time(100.0))
  guard eff is [SaveDoc(r1, _)] else { abort("expected SaveDoc") }
  let (ws, _) = ws.save_completed(r1, id, true)
  let (ws, eff) = ws.link_to_account(id)
  guard eff is [SaveDoc(r2, _)] else { abort("expected SaveDoc") }
  let (ws, eff) = ws.save_completed(r2, id, true)
  guard eff is [SaveDoc(_, _), Deliver(_, _, op)] else {
    abort("expected SaveDoc+Deliver")
  }
  let (ws, eff) = ws.delivery_completed(
    acc,
    id,
    op.id,
    Acknowledged(test_rev(rev)),
  )
  guard eff is [SaveDoc(r3, _)] else { abort("expected SaveDoc after ack") }
  let (ws, _) = ws.save_completed(r3, id, true)
  ws
}

///|
test "create, edit, autosave, link, and sync lifecycle" {
  let id = test_id("1")
  let acc = test_account("user-1")
  let ws = Workspace::empty().create(id, test_time(100.0))
  assert_true(ws.find(id).unwrap().ephemeral)
  assert_false(ws.is_listed(id))

  let (ws, eff) = ws.edit(id, "# Hello", test_time(200.0))
  assert_eq(eff, [ScheduleAutosave(id)])
  assert_true(ws.is_listed(id))

  let (ws, eff) = ws.autosave_elapsed(id)
  guard eff is [SaveDoc(req_id, doc)] else { fail("expected SaveDoc") }
  assert_eq(doc.text, "# Hello")
  let (ws, eff) = ws.save_completed(req_id, id, true)
  assert_eq(eff, [])
  assert_eq(ws.local_durability(), Durable)

  // Sign in and link document to account
  let (ws, eff) = ws.account_resolved(Resolved(acc, "Alice"))
  assert_eq(eff, [Discover(acc)])
  let (ws, eff) = ws.link_to_account(id)
  guard eff is [SaveDoc(req2, linked)] else { fail("expected SaveDoc on link") }
  assert_eq(linked.account, Some(acc))
  let (ws, eff) = ws.save_completed(req2, id, true)
  guard eff is [SaveDoc(_, _), Deliver(d_acc, d_id, op)] else {
    fail("expected SaveDoc+Deliver")
  }
  assert_eq(d_acc, acc)
  assert_eq(d_id, id)
  assert_eq(op.base_revision, 0.0)

  // Acknowledge delivery
  let (ws, eff) = ws.delivery_completed(
    acc,
    id,
    op.id,
    Acknowledged(test_rev(1.0)),
  )
  guard eff is [SaveDoc(req3, synced)] else {
    fail("expected SaveDoc after ack")
  }
  assert_eq(synced.sync, Synced(test_rev(1.0), "# Hello"))
  let (ws, _) = ws.save_completed(req3, id, true)
  assert_eq(ws.find(id).unwrap().sync, Synced(test_rev(1.0), "# Hello"))
}

///|
test "conflict detection and accept_remote" {
  let id = test_id("2")
  let acc = test_account("user-1")
  let (ws, _) = Workspace::empty().account_resolved(Resolved(acc, "Alice"))
  let (ws, eff) = ws.import_doc(id, "v1", test_time(100.0))
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let (ws, _) = ws.save_completed(r1, id, true)
  let (ws, eff) = ws.link_to_account(id)
  guard eff is [SaveDoc(r2, _)] else { fail("expected SaveDoc") }
  let (ws, eff) = ws.save_completed(r2, id, true)
  guard eff is [SaveDoc(_, _), Deliver(_, _, op)] else {
    fail("expected SaveDoc+Deliver")
  }

  // Server responds with RevisionConflict -> triggers FetchRemote
  let (ws, eff) = ws.delivery_completed(acc, id, op.id, RevisionConflict)
  assert_eq(eff, [FetchRemote(acc, id)])

  // Remote has newer version -> forks local branch into recovery Source and adopts remote on replica
  let remote = RemoteDocument::Present(
    test_rev(2.0),
    "server v2",
    test_time(300.0),
  )
  let (ws, eff) = ws.remote_fetched(acc, id, Found(remote))
  guard eff
    is [SaveDoc(_, recovery), SaveDoc(_, adopted), Forked(orig_id, rec_id)] else {
    fail("expected fork effects")
  }
  assert_eq(orig_id, id)
  assert_eq(recovery.id, rec_id)
  assert_eq(recovery.account, None)
  assert_eq(recovery.text, "v1")
  assert_eq(adopted.id, id)
  assert_eq(adopted.text, "server v2")
  assert_eq(adopted.sync, Synced(test_rev(2.0), "server v2"))
  assert_eq(ws.find(rec_id).unwrap().text, "v1")
  assert_eq(ws.find(id).unwrap().text, "server v2")
}

///|
test "transient Unavailable retry preserves exact OperationId" {
  let id = test_id("4")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id, acc, "v1", 1.0)
  let (ws, _) = ws.edit(id, "v2", test_time(200.0))
  let (ws, eff) = ws.autosave_elapsed(id)
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let (ws, eff) = ws.save_completed(r1, id, true)
  guard eff is [SaveDoc(_, _), Deliver(_, _, op1)] else {
    fail("expected SaveDoc+Deliver")
  }

  // Transient 503 / network abort persists pending op
  let (ws, eff) = ws.delivery_completed(acc, id, op1.id, Unavailable)
  assert_true(eff is [SaveDoc(_, _)])
  assert_true(ws.find(id).unwrap().sync is Failed(_, _, true, Some(_)))

  // Manual retry must reuse exact same OperationId for server idempotency
  let (ws, eff) = ws.retry_sync(id)
  guard eff is [Deliver(_, _, op2)] else { fail("expected Deliver on retry") }
  assert_eq(op2.id, op1.id)
  assert_eq(op2.base_revision, 1.0)

  // Acknowledge succeeds with retried op
  let (_, eff) = ws.delivery_completed(
    acc,
    id,
    op2.id,
    Acknowledged(test_rev(2.0)),
  )
  guard eff is [SaveDoc(_, synced)] else { fail("expected SaveDoc") }
  assert_eq(synced.sync, Synced(test_rev(2.0), "v2"))
}

///|
test "OperationRejected (422) rotates OperationId on retry" {
  let id = test_id("5")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id, acc, "v1", 1.0)
  let (ws, _) = ws.edit(id, "v2", test_time(200.0))
  let (ws, eff) = ws.autosave_elapsed(id)
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let (ws, eff) = ws.save_completed(r1, id, true)
  guard eff is [SaveDoc(_, _), Deliver(_, _, op1)] else {
    fail("expected SaveDoc+Deliver")
  }

  let (_, eff) = ws.delivery_completed(acc, id, op1.id, OperationRejected)
  guard eff is [SaveDoc(_, _), Deliver(_, _, op2)] else {
    fail("expected immediate rotated Deliver on 422")
  }
  assert_true(op2.id != op1.id)
  assert_eq(op2.base_revision, 1.0)
}

///|
test "DocumentTooLarge (413) blocks manual retry until user edits document" {
  let id = test_id("6")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id, acc, "v1", 1.0)
  let (ws, _) = ws.edit(id, "huge payload", test_time(200.0))
  let (ws, eff) = ws.autosave_elapsed(id)
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let (ws, eff) = ws.save_completed(r1, id, true)
  guard eff is [SaveDoc(_, _), Deliver(_, _, op1)] else {
    fail("expected SaveDoc+Deliver")
  }

  let (ws, eff) = ws.delivery_completed(acc, id, op1.id, DocumentTooLarge)
  guard eff is [SaveDoc(r2, failed_doc)] else { fail("expected SaveDoc") }
  assert_true(failed_doc.sync is Failed(_, _, false, None))
  let (ws, _) = ws.save_completed(r2, id, true)

  // Manual retry_sync is a no-op while non-retryable
  let (ws, eff) = ws.retry_sync(id)
  assert_eq(eff, [])

  // Editing shorter text clears Failed and auto-delivers with a fresh op
  let (ws, _) = ws.edit(id, "short", test_time(300.0))
  let (ws, eff) = ws.autosave_elapsed(id)
  guard eff is [SaveDoc(r3, _)] else { fail("expected SaveDoc") }
  let (_, eff) = ws.save_completed(r3, id, true)
  guard eff is [SaveDoc(_, _), Deliver(_, _, op2)] else {
    fail("expected SaveDoc+Deliver after editing shorter text")
  }
  assert_true(op2.id != op1.id)
  assert_eq(op2.content, Save("short", test_time(300.0)))
}

///|
test "in-flight edit during delivery pushes next revision after ack" {
  let id = test_id("7")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id, acc, "v1", 1.0)
  let (ws, _) = ws.edit(id, "v2", test_time(200.0))
  let (ws, eff) = ws.autosave_elapsed(id)
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let (ws, eff) = ws.save_completed(r1, id, true)
  guard eff is [SaveDoc(_, _), Deliver(_, _, op1)] else {
    fail("expected SaveDoc+Deliver v2")
  }

  // User edits to v3 while v2 is still in flight
  let (ws, _) = ws.edit(id, "v3", test_time(300.0))
  let (ws, eff) = ws.autosave_elapsed(id)
  guard eff is [SaveDoc(r2, _)] else { fail("expected SaveDoc v3") }
  let (ws, eff) = ws.save_completed(r2, id, true)
  assert_eq(eff, []) // still waiting for op1

  // Ack for v2 arrives -> persists Synced(2, "v2"), then save_completed triggers Deliver for v3
  let (ws, eff) = ws.delivery_completed(
    acc,
    id,
    op1.id,
    Acknowledged(test_rev(2.0)),
  )
  guard eff is [SaveDoc(r3, doc_after_ack)] else { fail("expected SaveDoc") }
  assert_eq(doc_after_ack.text, "v3")
  assert_eq(doc_after_ack.sync, Synced(test_rev(2.0), "v2"))
  let (_, eff) = ws.save_completed(r3, id, true)
  guard eff is [SaveDoc(_, _), Deliver(_, _, op2)] else {
    fail("expected follow-up SaveDoc+Deliver for v3")
  }
  assert_eq(op2.base_revision, 2.0)
  assert_eq(op2.content, Save("v3", test_time(300.0)))
}

///|
test "synced document deletion persists, delivers Delete, and removes locally after ack" {
  let id = test_id("8")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id, acc, "to delete", 1.0)

  let (ws, eff) = ws.delete(id)
  guard eff is [SaveDoc(r1, deleting_doc)] else {
    fail("expected SaveDoc for deleting synced doc")
  }
  assert_true(deleting_doc.deleting)
  let (ws, eff) = ws.save_completed(r1, id, true)
  guard eff is [SaveDoc(_, _), Deliver(d_acc, d_id, op)] else {
    fail("expected SaveDoc+Deliver(Delete) after saving deleting flag")
  }
  assert_false(ws.is_listed(id))
  assert_eq(ws.visible_docs().length(), 0)
  assert_eq(d_acc, acc)
  assert_eq(d_id, id)
  assert_eq(op.content, Delete)
  assert_eq(op.base_revision, 1.0)

  // Editing while deleting is ignored
  let (ws, edit_eff) = ws.edit(id, "nope", test_time(500.0))
  assert_eq(edit_eff, [])

  // Ack for Delete triggers local IndexedDB DeleteDoc
  let (ws, eff) = ws.delivery_completed(
    acc,
    id,
    op.id,
    Acknowledged(test_rev(2.0)),
  )
  guard eff is [DeleteDoc(del_req, del_id)] else {
    fail("expected DeleteDoc after Delete ack")
  }
  assert_eq(del_id, id)
  let ws = ws.delete_completed(del_req, id, true)
  assert_eq(ws.find(id), None)
}

///|
test "local delete failure restores doc without clobbering Saved" {
  let id = test_id("9")
  let (ws, eff) = Workspace::empty().import_doc(id, "local", test_time(100.0))
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let (ws, _) = ws.save_completed(r1, id, true)

  let (ws, eff) = ws.delete(id)
  guard eff is [DeleteDoc(del_req, _)] else { fail("expected DeleteDoc") }
  let ws = ws.delete_completed(del_req, id, false)
  let doc = ws.find(id).unwrap()
  assert_false(doc.deleting)
  assert_eq(doc.save, Saved)
  assert_eq(ws.local_durability(), Durable)
}

///|
test "load_storage preserves SignedIn session and triggers replica sync" {
  let acct = test_account("user-1")
  let id = test_id("9")
  let (ws, _) = Workspace::empty().account_resolved(Resolved(acct, "Writer"))
  let stored : StoredWorkspace = {
    docs: [
      {
        id,
        text: "Offline draft",
        saved_text: Some("Offline draft"),
        changed_at: test_time(100.0),
        account: Some(acct),
        sync: Local,
        save: Saved,
        deleting: false,
        ephemeral: false,
        edit_seq: 0,
      },
    ],
    editing_hint: Some(id),
  }
  let (ws, eff) = ws.load_storage(stored)
  assert_eq(ws.session, SignedIn(acct, "Writer"))
  assert_true(ws.find(id) is Some(_))
  assert_true(eff is [SaveDoc(_, _), Deliver(_, _, _)])
}

///|
test "exact revert to saved_text clears Dirty without extra save and stale seq is ignored" {
  let id = test_id("a")
  let ws = Workspace::empty().create(id, test_time(100.0))
  let (ws, _) = ws.edit(id, "Saved body", test_time(200.0))
  let seq1 = ws.find(id).unwrap().edit_seq
  let (ws, eff) = ws.autosave_elapsed(id, seq=seq1)
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let (ws, _) = ws.save_completed(r1, id, true)
  assert_eq(ws.local_durability(), Durable)
  let (ws, eff2) = ws.edit(id, "Saved body!", test_time(300.0))
  assert_eq(eff2, [ScheduleAutosave(id)])
  let seq2 = ws.find(id).unwrap().edit_seq
  let (ws_stale, eff_stale) = ws.autosave_elapsed(id, seq=seq1)
  assert_eq(eff_stale, [])
  assert_eq(ws_stale, ws)
  let (ws, eff3) = ws.edit(id, "Saved body", test_time(400.0))
  assert_eq(eff3, [])
  assert_true(ws.find(id) is Some({ save: Saved, .. }))
  assert_eq(ws.local_durability(), Durable)
  let (_, eff_stale2) = ws.autosave_elapsed(id, seq=seq2)
  assert_eq(eff_stale2, [])
}

///|
test "replica delete persistence failure restores deleting to false" {
  let acct = test_account("user-1")
  let id = test_id("b")
  let (ws, _) = Workspace::empty().account_resolved(Resolved(acct, "Writer"))
  let stored : StoredWorkspace = {
    docs: [
      {
        id,
        text: "Synced body",
        saved_text: Some("Synced body"),
        changed_at: test_time(100.0),
        account: Some(acct),
        sync: Synced(test_rev(1.0), "Synced body"),
        save: Saved,
        deleting: false,
        ephemeral: false,
        edit_seq: 0,
      },
    ],
    editing_hint: None,
  }
  let (ws, _) = ws.load_storage(stored)
  let (ws, del_eff) = ws.delete(id)
  guard del_eff is [SaveDoc(r1, _)] else {
    fail("expected SaveDoc for replica delete")
  }
  let (ws, _) = ws.save_completed(r1, id, false)
  assert_true(ws.find(id) is Some({ deleting: false, save: Saved, .. }))
}

///|
test "AccountChanged (401) resets session to Checking and preserves local edits" {
  let id = test_id("a")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id, acc, "v1", 1.0)
  let (ws, _) = ws.edit(id, "local draft", test_time(200.0))
  let (ws, eff) = ws.autosave_elapsed(id)
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let (ws, eff) = ws.save_completed(r1, id, true)
  guard eff is [SaveDoc(_, _), Deliver(_, _, op)] else {
    fail("expected SaveDoc+Deliver")
  }

  // Stale op_id is ignored
  let (ws_ignored, eff_ignored) = ws.delivery_completed(
    acc,
    id,
    OperationId::generate(),
    AccountChanged,
  )
  assert_eq(eff_ignored, [])
  assert_eq(ws_ignored.session, SignedIn(acc, "Alice"))

  // Matching op_id triggers AccountChanged -> Checking + ResolveAccount
  let (ws, eff) = ws.delivery_completed(acc, id, op.id, AccountChanged)
  assert_true(eff is [SaveDoc(_, _), ResolveAccount])
  assert_eq(ws.session, Checking)
  assert_eq(ws.find(id).unwrap().text, "local draft")
}

///|
test "remote_fetched handles clean update, remote deletion, convergence, and edit-to-diverged" {
  let id = test_id("b")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id, acc, "v1", 1.0)

  // 1. Clean local + remote present -> UpdateAvailable
  let remote_v2 = RemoteDocument::Present(test_rev(2.0), "v2", test_time(200.0))
  let (ws, eff) = ws.remote_fetched(acc, id, Found(remote_v2))
  guard eff is [SaveDoc(r1, d1)] else { fail("expected SaveDoc") }
  assert_eq(d1.sync, UpdateAvailable(Some(test_rev(1.0)), remote_v2))
  let (ws, _) = ws.save_completed(r1, id, true)

  // 2. Editing while UpdateAvailable promotes to Diverged
  let (ws, _) = ws.edit(id, "local v2", test_time(250.0))
  assert_eq(ws.find(id).unwrap().sync, Diverged(Some(test_rev(1.0)), remote_v2))

  // 3. Remote text identical to local text converges directly to Synced
  let remote_same = RemoteDocument::Present(
    test_rev(3.0),
    "local v2",
    test_time(300.0),
  )
  let (ws, eff) = ws.remote_fetched(acc, id, Found(remote_same))
  guard eff is [SaveDoc(r2, d2)] else { fail("expected SaveDoc") }
  assert_eq(d2.sync, Synced(test_rev(3.0), "local v2"))
  let (ws, _) = ws.save_completed(r2, id, true)

  // 4. Remote Deleted while clean -> UpdateAvailable(..., Deleted) -> accept_remote deletes locally
  let (ws, eff) = ws.remote_fetched(acc, id, Found(Deleted(test_rev(4.0))))
  guard eff is [SaveDoc(r3, d3)] else { fail("expected SaveDoc") }
  assert_eq(
    d3.sync,
    UpdateAvailable(Some(test_rev(3.0)), Deleted(test_rev(4.0))),
  )
  let (ws, _) = ws.save_completed(r3, id, true)
  let (_, eff) = ws.accept_remote(id)
  guard eff is [DeleteDoc(_, del_id)] else { fail("expected DeleteDoc") }
  assert_eq(del_id, id)
}

///|
test "discovery fetches newer revisions, logout hides account docs, and sign-out failure is retryable" {
  let id_local = test_id("c")
  let id_synced = test_id("d")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id_synced, acc, "synced", 1.0)
  let (ws, eff) = ws.import_doc(id_local, "local only", test_time(50.0))
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let (ws, _) = ws.save_completed(r1, id_local, true)

  // Discovery reports rev 2 for id_synced -> emits FetchRemote
  let (ws, eff) = ws.discovery_completed(
    acc,
    Discovered([
      Present(id_synced, test_rev(2.0), "synced v2", test_time(400.0)),
    ]),
  )
  assert_eq(ws.catalog_status, Ready)
  assert_eq(eff, [FetchRemote(acc, id_synced)])

  // Logout failure -> SignOutFailed -> retry succeeds -> hides account doc, keeps local doc
  let (ws, eff) = ws.begin_logout()
  assert_eq(eff, [SignOut])
  let ws = ws.logout_completed(false)
  assert_eq(ws.session, SignOutFailed(acc, "Alice"))
  let (ws, eff) = ws.begin_logout()
  assert_eq(eff, [SignOut])
  let ws = ws.logout_completed(true)
  assert_eq(ws.session, SignedOut)
  assert_true(ws.is_listed(id_local))
  assert_false(ws.is_listed(id_synced))
}

///|
test "save failure, stale save_completed, and dirty-during-saving re-persist" {
  let id = test_id("e")
  let (ws, eff) = Workspace::empty().import_doc(id, "v1", test_time(100.0))
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }

  // Stale req_id is ignored
  let (ws, eff) = ws.save_completed(r1 + 99, id, false)
  assert_eq(eff, [])
  assert_eq(ws.find(id).unwrap().save, Saving(r1))

  // Real failure -> SaveFailed -> retry_save re-persists
  let (ws, _) = ws.save_completed(r1, id, false)
  assert_eq(ws.find(id).unwrap().save, SaveFailed)
  let (ws, eff) = ws.retry_save(id)
  guard eff is [SaveDoc(r2, _)] else { fail("expected SaveDoc on retry_save") }

  // Edit while Saving marks Dirty; when old SaveDoc completes ok, it immediately re-persists
  let (ws, _) = ws.edit(id, "v2", test_time(200.0))
  assert_eq(ws.find(id).unwrap().save, Dirty)
  let (ws, eff) = ws.save_completed(r2, id, true)
  guard eff is [SaveDoc(r3, doc)] else {
    fail("expected immediate SaveDoc for dirty edit during save")
  }
  assert_eq(doc.text, "v2")
  let (ws, _) = ws.save_completed(r3, id, true)
  assert_eq(ws.local_durability(), Durable)
}

///|
test "encode_doc and decode_storage_entry round-trip" {
  let id = test_id("3")
  let acc = test_account("user-2")
  let doc : Doc = {
    id,
    text: "# Title\n\nBody text",
    saved_text: Some("# Title\n\nBody text"),
    changed_at: test_time(500.0),
    account: Some(acc),
    sync: Synced(test_rev(4.0), "# Title\n\nBody text"),
    save: Saved,
    deleting: false,
    ephemeral: false,
    edit_seq: 0,
  }
  let key = doc_storage_key(doc)
  let encoded = encode_doc(doc)
  assert_eq(decode_storage_entry(key, encoded), Some(doc))
}

///|
test "derived JSON codec round-trips Local, Synced, UpdateAvailable, and Diverged docs" {
  let id = DocumentId::parse("11111111-1111-4111-8111-000000000042")
  let acct = AccountId::parse("user-1")
  let rev = SavedRevision::parse(3.0)
  let t = ChangeTime::parse(1700000000000.0)
  let samples : Array[Doc] = [
    {
      id,
      text: "Local note",
      saved_text: Some("Local note"),
      changed_at: t,
      account: None,
      sync: Local,
      save: Saved,
      deleting: false,
      ephemeral: false,
      edit_seq: 0,
    },
    {
      id,
      text: "Synced note",
      saved_text: Some("Synced note"),
      changed_at: t,
      account: Some(acct),
      sync: Synced(rev, "Synced note"),
      save: Saved,
      deleting: false,
      ephemeral: false,
      edit_seq: 0,
    },
    {
      id,
      text: "Local copy",
      saved_text: Some("Local copy"),
      changed_at: t,
      account: Some(acct),
      sync: UpdateAvailable(
        Some(rev),
        Present(SavedRevision::parse(4.0), "Remote", t),
      ),
      save: Saved,
      deleting: false,
      ephemeral: false,
      edit_seq: 0,
    },
    {
      id,
      text: "Diverged copy",
      saved_text: Some("Diverged copy"),
      changed_at: t,
      account: Some(acct),
      sync: Diverged(Some(rev), Deleted(SavedRevision::parse(5.0))),
      save: Saved,
      deleting: true,
      ephemeral: false,
      edit_seq: 0,
    },
  ]
  for doc in samples {
    assert_eq(
      decode_storage_entry(doc_storage_key(doc), encode_doc(doc)),
      Some(doc),
    )
  }
  assert_eq(
    decode_storage_entry(
      "source/v1/bad", "{\"document_id\":\"bad\",\"text\":\"x\",\"changed_at\":0}",
    ),
    None,
  )
  // Legacy encodeReadyReplica fixture without workspace_sync field decodes cleanly.
  let legacy_header = "{\"account_id\":\"user-1\",\"document_id\":\"11111111-1111-4111-8111-000000000042\",\"generation\":0,\"state\":{\"kind\":\"live\",\"current\":0,\"changed_at\":0,\"baseline\":{\"kind\":\"missing\"},\"phase\":{\"kind\":\"ready\"}},\"recovery_document_id\":null,\"text_lengths\":[5]}"
  let legacy_raw = "loomark-replica\n" +
    legacy_header.length().to_string() +
    "\n" +
    legacy_header +
    "hello"
  let legacy_doc = decode_storage_entry(
    replica_storage_key(acct, id),
    legacy_raw,
  )
  assert_true(
    legacy_doc is Some({ text: "hello", account: Some(_), sync: Local, .. }),
  )
}

///|
test "remote_fetched Tombstone removes remote-only document from catalog" {
  let acc = test_account("acct-1")
  let id = test_id("9")
  let (ws, _) = Workspace::empty().account_resolved(Resolved(acc, "Alice"))
  let (ws, _) = ws.discovery_completed(
    acc,
    Discovered([Present(id, test_rev(1.0), "Preview", test_time(100.0))]),
  )
  assert_true(ws.is_listed(id))
  let (ws, _) = ws.open_remote(id)
  let (ws, _) = ws.remote_fetched(acc, id, Found(Deleted(test_rev(2.0))))
  assert_eq(ws.remote_open, Idle)
  assert_eq(ws.is_listed(id), false)
}

///|
test "discovery_completed with newer rev cancels in-flight opening_commit and refetches" {
  let acc = test_account("acct-1")
  let id = test_id("a")
  let (ws, _) = Workspace::empty().account_resolved(Resolved(acc, "Alice"))
  let (ws, _) = ws.discovery_completed(
    acc,
    Discovered([Present(id, test_rev(1.0), "Journal 1", test_time(100.0))]),
  )
  let (ws, _) = ws.open_remote(id)
  let (ws, effs) = ws.remote_fetched(
    acc,
    id,
    Found(Present(test_rev(1.0), "Journal 1", test_time(100.0))),
  )
  assert_true(ws.is_committing(id))
  assert_true(effs.iter().any(e => e is SaveDoc(_, _)))
  // Newer revision arrives while SaveDoc is still in flight
  let (ws, effs) = ws.discovery_completed(
    acc,
    Discovered([Present(id, test_rev(2.0), "Journal 2", test_time(200.0))]),
  )
  assert_eq(ws.remote_open, Fetching(id))
  assert_eq(ws.find(id), None)
  assert_true(effs.iter().any(e => e is FetchRemote(_, fid) && fid == id))
}

///|
test "local-only replica delete persists deleting state before DeleteDoc and rolls back on save failure" {
  let acc = test_account("acct-1")
  let id = test_id("b")
  let doc : Doc = {
    id,
    text: "Local replica",
    saved_text: Some("Local replica"),
    changed_at: test_time(100.0),
    account: Some(acc),
    sync: Local,
    save: Saved,
    deleting: false,
    ephemeral: false,
    edit_seq: 0,
  }
  let ws = { ..Workspace::empty(), docs: Map::from_array([(id, doc)]), }
  let (ws, _) = ws.account_resolved(Resolved(acc, "Alice"))
  let (ws, effs) = ws.delete(id)
  assert_true(effs.iter().any(e => e is SaveDoc(_, saved) && saved.deleting))
  assert_false(effs.iter().any(e => e is DeleteDoc(_, _)))
  // Failing the persist restores deleting=false so user can retry
  guard effs.iter().find_first(e => e is SaveDoc(_, _)) is Some(SaveDoc(req, _)) else {
    abort("expected SaveDoc")
  }
  let (ws_failed, _) = ws.save_completed(req, id, false)
  assert_true(ws_failed.find(id) is Some(d) && !d.deleting)
  // Succeeding the persist emits DeleteDoc since there is no server baseline
  let (ws_ok, ok_effs) = ws.save_completed(req, id, true)
  assert_true(ok_effs.iter().any(e => e is DeleteDoc(_, did) && did == id))
  ignore(ws_ok)
}

///|
test "account transitions and open_remote clean up uncommitted Committing docs" {
  let acc1 = test_account("acct-1")
  let acc2 = test_account("acct-2")
  let id1 = test_id("c")
  let id2 = test_id("d")
  let (ws, _) = Workspace::empty().account_resolved(Resolved(acc1, "Alice"))
  let (ws, _) = ws.discovery_completed(
    acc1,
    Discovered([
      Present(id1, test_rev(1.0), "One", test_time(100.0)),
      Present(id2, test_rev(1.0), "Two", test_time(200.0)),
    ]),
  )
  let (ws, _) = ws.open_remote(id1)
  let (committing, _) = ws.remote_fetched(
    acc1,
    id1,
    Found(Present(test_rev(1.0), "One", test_time(100.0))),
  )
  assert_true(committing.is_committing(id1))
  assert_true(committing.find(id1) is Some(_))

  // Switching to another remote doc cleans up the previous uncommitted doc.
  let (switched, _) = committing.open_remote(id2)
  assert_eq(switched.remote_open, Fetching(id2))
  assert_eq(switched.find(id1), None)

  // SignedOut cleans up the uncommitted doc.
  let (signed_out, _) = committing.account_resolved(SignedOut)
  assert_eq(signed_out.remote_open, Idle)
  assert_eq(signed_out.find(id1), None)

  // Resolving a different account cleans up the uncommitted doc.
  let (other_acc, _) = committing.account_resolved(Resolved(acc2, "Bob"))
  assert_eq(other_acc.remote_open, Idle)
  assert_eq(other_acc.find(id1), None)

  // Logging out cleans up the uncommitted doc.
  let (logging_out, _) = committing.begin_logout()
  let logged_out = logging_out.logout_completed(true)
  assert_eq(logged_out.remote_open, Idle)
  assert_eq(logged_out.find(id1), None)
}

///|
test "replica codec encodes baseline and sending phase and preserves OperationId across reload" {
  let id = test_id("c")
  let acc = test_account("user-1")
  let ws = setup_synced_doc(id, acc, "v1", 1.0)
  // Synced doc encodes present baseline and ready phase
  let synced_doc = ws.find(id).unwrap()
  let synced_raw = encode_doc(synced_doc)
  assert_true(synced_raw.contains("\"kind\":\"present\""))
  assert_true(synced_raw.contains("\"revision\":1"))
  assert_true(synced_raw.contains("\"kind\":\"ready\""))

  // Edit -> save -> Pending op encodes sending phase with operation_id
  let (ws, _) = ws.edit(id, "v2", test_time(200.0))
  let (ws, eff) = ws.autosave_elapsed(id)
  guard eff is [SaveDoc(r1, _)] else { fail("expected SaveDoc") }
  let (_, eff) = ws.save_completed(r1, id, true)
  guard eff is [SaveDoc(_, pending_doc), Deliver(_, _, op1)] else {
    fail("expected SaveDoc+Deliver")
  }
  let key = doc_storage_key(pending_doc)
  let raw = encode_doc(pending_doc)
  assert_true(raw.contains("\"kind\":\"sending\""))
  assert_true(raw.contains(op1.id.value()))

  // Simulated browser restart: decode_storage_entry -> account_resolved retries exact same OperationId
  guard decode_storage_entry(key, raw) is Some(reloaded) else {
    fail("expected reloaded replica")
  }
  let (booted, _) = Workspace::empty().load_storage({
    docs: [reloaded],
    editing_hint: Some(id),
  })
  let (_, boot_eff) = booted.account_resolved(Resolved(acc, "Alice"))
  guard boot_eff is [Discover(_), Deliver(_, _, op2)] else {
    fail("expected Discover + Deliver with preserved op_id on reload")
  }
  assert_eq(op2.id, op1.id)
}
