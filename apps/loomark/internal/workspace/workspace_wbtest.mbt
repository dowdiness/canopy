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
  guard eff is [Deliver(d_acc, d_id, op)] else { fail("expected Deliver") }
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
  guard eff is [Deliver(_, _, op)] else { fail("expected Deliver") }

  // Server responds with RevisionConflict -> triggers FetchRemote
  let (ws, eff) = ws.delivery_completed(acc, id, op.id, RevisionConflict)
  assert_eq(eff, [FetchRemote(acc, id)])

  // Remote has newer version -> Diverged
  let remote = RemoteDocument::Present(
    test_rev(2.0),
    "server v2",
    test_time(300.0),
  )
  let (ws, eff) = ws.remote_fetched(acc, id, Found(remote))
  guard eff is [SaveDoc(r3, diverged)] else { fail("expected SaveDoc") }
  assert_eq(diverged.sync, Diverged(None, remote))
  let (ws, _) = ws.save_completed(r3, id, true)

  // Accept remote overwrites local text cleanly
  let (_, eff) = ws.accept_remote(id)
  guard eff is [SaveDoc(_, accepted)] else { fail("expected SaveDoc") }
  assert_eq(accepted.text, "server v2")
  assert_eq(accepted.sync, Synced(test_rev(2.0), "server v2"))
}

///|
test "encode_doc and decode_doc round-trip" {
  let id = test_id("3")
  let acc = test_account("user-2")
  let doc : Doc = {
    id,
    text: "# Title\n\nBody text",
    changed_at: test_time(500.0),
    account: Some(acc),
    sync: Synced(test_rev(4.0), "# Title\n\nBody text"),
    save: Saved,
    deleting: false,
    ephemeral: false,
  }
  let encoded = encode_doc(doc)
  assert_eq(decode_doc(encoded), Some(doc))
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
      changed_at: t,
      account: None,
      sync: Local,
      save: Saved,
      deleting: false,
      ephemeral: false,
    },
    {
      id,
      text: "Synced note",
      changed_at: t,
      account: Some(acct),
      sync: Synced(rev, "Synced note"),
      save: Saved,
      deleting: false,
      ephemeral: false,
    },
    {
      id,
      text: "Local copy",
      changed_at: t,
      account: Some(acct),
      sync: UpdateAvailable(
        Some(rev),
        Present(SavedRevision::parse(4.0), "Remote", t),
      ),
      save: Saved,
      deleting: false,
      ephemeral: false,
    },
    {
      id,
      text: "Diverged copy",
      changed_at: t,
      account: Some(acct),
      sync: Diverged(Some(rev), Deleted(SavedRevision::parse(5.0))),
      save: Saved,
      deleting: true,
      ephemeral: false,
    },
  ]
  for doc in samples {
    assert_eq(decode_doc(encode_doc(doc)), Some(doc))
  }
  assert_eq(decode_doc("{\"id\":\"not-a-uuid\"}"), None)
}
