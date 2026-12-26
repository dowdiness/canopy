///|
fn test_ids() -> @core.IdGen {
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
      @protocol.DocumentId::parse("10000000-0000-4000-8000-" + pad12(n)) catch {
        _ => abort("invalid test doc uuid")
      }
    },
    operation_id: () => {
      let n = op_seq.val
      op_seq.val = n + 1
      @protocol.OperationId::parse("20000000-0000-4000-8000-" + pad12(n)) catch {
        _ => abort("invalid test op uuid")
      }
    },
  }
}

///|
fn test_id(suffix : String) -> @protocol.DocumentId {
  @protocol.DocumentId::parse("11111111-1111-4111-8111-11111111111" + suffix) catch {
    _ => abort("invalid test uuid")
  }
}

///|
fn test_account(name : String) -> @protocol.AccountId {
  @protocol.AccountId::parse(name) catch {
    _ => abort("invalid account")
  }
}

///|
fn test_time(ms : Double) -> @protocol.ChangeTime {
  @protocol.ChangeTime::parse(ms) catch {
    _ => abort("invalid time")
  }
}

///|
fn test_rev(n : Double) -> @protocol.SavedRevision {
  @protocol.SavedRevision::parse(n) catch {
    _ => abort("invalid rev")
  }
}

///|
/// In-memory `StorageDriver` backed by `core`'s canonical storage codec so
/// tests exercise real WAL persistence and reload round-trips.
priv struct FakeStorage {
  open_failure : @core.OpenFailure?
  records : Map[String, String]
  mut fail_save : Bool
  mut fail_saves_remaining : Int32
  mut fail_delete : Bool
  saved_ids : Array[@protocol.DocumentId]
  forked_pairs : Array[(@protocol.DocumentId, @protocol.DocumentId)]
  deleted_ids : Array[@protocol.DocumentId]
}

///|
fn FakeStorage::FakeStorage(open_failure? : @core.OpenFailure) -> FakeStorage {
  {
    open_failure,
    records: Map([]),
    fail_save: false,
    fail_saves_remaining: 0,
    fail_delete: false,
    saved_ids: [],
    forked_pairs: [],
    deleted_ids: [],
  }
}

///|
fn FakeStorage::decoded_doc(
  self : FakeStorage,
  key : String,
) -> @core.StoredDoc? {
  match self.records.get(key) {
    Some(raw) => @core.decode_storage_entry(key, raw)
    None => None
  }
}

///|
impl @core.StorageDriver for FakeStorage with fn open(self) {
  match self.open_failure {
    Some(failure) => Err(failure)
    None => {
      let docs : Array[@core.StoredDoc] = []
      for key, raw in self.records {
        if @core.decode_storage_entry(key, raw) is Some(doc) {
          docs.push(doc)
        }
      }
      Ok(docs)
    }
  }
}

///|
impl @core.StorageDriver for FakeStorage with fn save_doc(self, doc) {
  self.saved_ids.push(doc.id)
  if self.fail_saves_remaining > 0 {
    self.fail_saves_remaining -= 1
    return false
  }
  if self.fail_save {
    return false
  }
  if @core.superseded_storage_key(doc) is Some(old_key) {
    self.records.remove(old_key)
  }
  self.records[@core.doc_storage_key(doc)] = @core.encode_doc(doc)
  true
}

///|
impl @core.StorageDriver for FakeStorage with fn commit_fork(
  self,
  recovery,
  adopted,
) {
  self.forked_pairs.push((adopted.id, recovery.id))
  if self.fail_save {
    return false
  }
  self.records[@core.doc_storage_key(recovery)] = @core.encode_doc(recovery)
  self.records[@core.doc_storage_key(adopted)] = @core.encode_doc(adopted)
  true
}

///|
impl @core.StorageDriver for FakeStorage with fn delete_doc(self, id, account) {
  self.deleted_ids.push(id)
  if self.fail_delete {
    return false
  }
  let key = match account {
    Some(acc) => @core.replica_storage_key(acc, id)
    None => @core.local_storage_key(id)
  }
  self.records.remove(key)
  true
}

///|
priv struct FakeTransport {
  account_result : @core.AccountResult
  mut sign_out_ok : Bool
  mut discover_result : @core.DiscoveryResult
  remote_docs : Map[@protocol.DocumentId, @core.RemoteResult]
  deliver_overrides : Map[@protocol.DocumentId, @core.DeliveryResult]
  mut next_rev : Double
  mut resolve_calls : Int32
  mut discover_calls : Int32
  mut deliver_calls : Int32
}

///|
fn FakeTransport::FakeTransport(
  account~ : @core.AccountResult = Resolved(test_account("acc-1"), "Alice"),
  entries~ : Array[@protocol.RemoteEntry] = [],
  next_rev~ : Double = 2.0,
) -> FakeTransport {
  {
    account_result: account,
    sign_out_ok: true,
    discover_result: Discovered(entries),
    remote_docs: Map([]),
    deliver_overrides: Map([]),
    next_rev,
    resolve_calls: 0,
    discover_calls: 0,
    deliver_calls: 0,
  }
}

///|
impl @core.TransportDriver for FakeTransport with fn resolve_account(self) {
  self.resolve_calls += 1
  self.account_result
}

///|
impl @core.TransportDriver for FakeTransport with fn sign_out(self) {
  self.sign_out_ok
}

///|
impl @core.TransportDriver for FakeTransport with fn discover(self, _account) {
  self.discover_calls += 1
  self.discover_result
}

///|
impl @core.TransportDriver for FakeTransport with fn fetch(self, _account, id) {
  self.remote_docs.get(id).unwrap_or(Found(Missing))
}

///|
impl @core.TransportDriver for FakeTransport with fn deliver(
  self,
  _account,
  id,
  _op,
) {
  self.deliver_calls += 1
  match self.deliver_overrides.get(id) {
    Some(res) => res
    None => {
      let rev = test_rev(self.next_rev)
      self.next_rev += 1.0
      Acknowledged(rev)
    }
  }
}

///|
/// Helper: seed a synced document at rev 1.0 into `storage` by opening a
/// remote document through the real runner pipeline.
async fn seed_synced_doc(
  storage : FakeStorage,
  acc : @protocol.AccountId,
  id : @protocol.DocumentId,
  text : String,
  rev~ : Double = 1.0,
  time~ : Double = 1000.0,
) -> Unit {
  let t = FakeTransport(account=Resolved(acc, "Alice"), entries=[
    Present(id, test_rev(rev), text, test_time(time), path=None),
  ])
  t.remote_docs[id] = Found(
    Present(test_rev(rev), text, test_time(time), path=None),
  )
  guard Runner::open(storage~, transport=t, ids=test_ids()) is Ok((runner, _)) else {
    abort("seed open failed")
  }
  let report = runner.apply((ws, _ids) => ws.open_remote(id))
  guard report.outcome is Synced else { abort("seed open_remote failed") }
}

///|
async test "WAL recovery across restart drains pending op and reaches Synced" {
  let acc = test_account("acc-1")
  let id = test_id("1")
  let storage = FakeStorage()
  seed_synced_doc(storage, acc, id, "v1")

  // Process 1: edit while network is unavailable -> durable WAL RetryWait(Some(op)).
  let offline = FakeTransport(account=Resolved(acc, "Alice"))
  offline.deliver_overrides[id] = Unavailable
  guard Runner::open(storage~, transport=offline, ids=test_ids()) is Ok((r1, _)) else {
    fail("expected Ok")
  }
  let edit_report = r1.apply((ws, _ids) => {
    ws.edit(id, "v2 offline", test_time(2000.0))
  })
  @debug.assert_eq(edit_report.outcome, NeedsAttention)
  @debug.assert_eq(edit_report.attention, [RetryWait(id~)])

  // Process 2: reopen same storage with healthy transport -> WAL replays to Synced.
  let online = FakeTransport(account=Resolved(acc, "Alice"), next_rev=2.0)
  guard Runner::open(storage~, transport=online, ids=test_ids())
    is Ok((r2, report)) else {
    fail("expected Ok")
  }
  @debug.assert_eq(report.outcome, Synced)
  @debug.assert_eq(report.attention, [])
  @debug.assert_eq(online.resolve_calls, 1)
  @debug.assert_eq(online.discover_calls, 1)
  @debug.assert_eq(online.deliver_calls, 1)
  guard r2.workspace().find(id) is Some(doc) else { fail("missing doc") }
  assert_true(doc.sync_phase() is Some(Ready))
  @debug.assert_eq(doc.text, "v2 offline")
  @debug.assert_eq(doc.baseline().revision(), Some(test_rev(2.0)))
}

///|
async test "apply edit skips ScheduleAutosave timer and auto-flushes to Synced" {
  let acc = test_account("acc-1")
  let id = test_id("1")
  let storage = FakeStorage()
  seed_synced_doc(storage, acc, id, "hello")
  let transport = FakeTransport(account=Resolved(acc, "Alice"), next_rev=2.0)
  guard Runner::open(storage~, transport~, ids=test_ids()) is Ok((runner, _)) else {
    fail("expected Ok")
  }
  let report = runner.apply((ws, _ids) => {
    ws.edit(id, "hello world", test_time(2000.0))
  })
  @debug.assert_eq(report.outcome, Synced)
  @debug.assert_eq(report.attention, [])
  @debug.assert_eq(transport.deliver_calls, 1)
  guard runner.workspace().find(id) is Some(doc) else { fail("missing doc") }
  @debug.assert_eq(doc.text, "hello world")
  assert_true(doc.save_state() is Saved)
  @debug.assert_eq(doc.baseline().revision(), Some(test_rev(2.0)))

  // Editing with identical text is a zero-step no-op.
  let noop = runner.apply((ws, _ids) => {
    ws.edit(id, "hello world", test_time(3000.0))
  })
  @debug.assert_eq(noop.outcome, Synced)
  @debug.assert_eq(noop.steps, 0)
}

///|
async test "remote newer revision surfaces UpdateAvailable and accept_remote resolves it" {
  let acc = test_account("acc-1")
  let id = test_id("1")
  let t2 = test_time(2000.0)
  let remote : @protocol.RemoteDocument = Present(
    test_rev(2.0),
    "server text",
    t2,
    path=None,
  )
  let storage = FakeStorage()
  seed_synced_doc(storage, acc, id, "local text")

  let transport = FakeTransport(account=Resolved(acc, "Alice"), entries=[
    Present(id, test_rev(2.0), "server text", t2, path=None),
  ])
  transport.remote_docs[id] = Found(remote)
  guard Runner::open(storage~, transport~, ids=test_ids())
    is Ok((runner, report)) else {
    fail("expected Ok")
  }
  @debug.assert_eq(report.outcome, NeedsAttention)
  @debug.assert_eq(report.attention, [UpdateAvailable(id~, remote~)])

  let accepted = runner.apply((ws, ids) => ws.accept_remote(id, ids~))
  @debug.assert_eq(accepted.outcome, Synced)
  @debug.assert_eq(accepted.attention, [])
  guard runner.workspace().find(id) is Some(doc) else { fail("missing doc") }
  @debug.assert_eq(doc.text, "server text")
  @debug.assert_eq(doc.baseline().revision(), Some(test_rev(2.0)))
}

///|
async test "remote deletion against unsynced local edit and editing UpdateAvailable surface Diverged" {
  let acc = test_account("acc-1")
  let id = test_id("1")
  let t2 = test_time(2000.0)
  let remote : @protocol.RemoteDocument = Deleted(test_rev(2.0))
  let storage = FakeStorage()
  seed_synced_doc(storage, acc, id, "original")

  let transport = FakeTransport(account=Resolved(acc, "Alice"))
  transport.deliver_overrides[id] = RevisionConflict
  transport.remote_docs[id] = Found(remote)
  guard Runner::open(storage~, transport~, ids=test_ids()) is Ok((runner, _)) else {
    fail("expected Ok")
  }
  let report = runner.apply((ws, _ids) => ws.edit(id, "local edit", t2))
  @debug.assert_eq(report.outcome, NeedsAttention)
  @debug.assert_eq(report.attention, [Diverged(id~, remote~)])

  // Editing a document in UpdateAvailable also transitions to Diverged.
  let id2 = test_id("2")
  let remote2 : @protocol.RemoteDocument = Present(
    test_rev(2.0),
    "v2",
    t2,
    path=None,
  )
  let storage2 = FakeStorage()
  seed_synced_doc(storage2, acc, id2, "v1")
  let transport2 = FakeTransport(account=Resolved(acc, "Alice"), entries=[
    Present(id2, test_rev(2.0), "v2", t2, path=None),
  ])
  transport2.remote_docs[id2] = Found(remote2)
  guard Runner::open(storage=storage2, transport=transport2, ids=test_ids())
    is Ok((runner2, _)) else {
    fail("expected Ok")
  }
  let diverged = runner2.apply((ws, _ids) => ws.edit(id2, "v1-local", t2))
  @debug.assert_eq(diverged.outcome, NeedsAttention)
  @debug.assert_eq(diverged.attention, [Diverged(id=id2, remote=remote2)])
}

///|
async test "concurrent Present edit performs CommitFork and emits Forked event" {
  let acc = test_account("acc-1")
  let id = test_id("1")
  let t2 = test_time(2000.0)
  let storage = FakeStorage()
  seed_synced_doc(storage, acc, id, "base")

  let transport = FakeTransport(account=Resolved(acc, "Alice"))
  transport.deliver_overrides[id] = RevisionConflict
  transport.remote_docs[id] = Found(
    Present(test_rev(2.0), "remote edit", t2, path=None),
  )
  guard Runner::open(storage~, transport~, ids=test_ids()) is Ok((runner, _)) else {
    fail("expected Ok")
  }
  let report = runner.apply((ws, _ids) => ws.edit(id, "my concurrent edit", t2))
  @debug.assert_eq(report.outcome, Synced)
  @debug.assert_eq(report.attention, [])
  @debug.assert_eq(storage.forked_pairs.length(), 1)
  let (adopted_id, recovery_id) = storage.forked_pairs[0]
  @debug.assert_eq(adopted_id, id)
  assert_true(
    report.events
    .iter()
    .any(e => e is Forked(orig, rec) && orig == id && rec == recovery_id),
  )
  guard runner.workspace().find(id) is Some(adopted) else {
    fail("missing adopted")
  }
  guard runner.workspace().find(recovery_id) is Some(recovery) else {
    fail("missing recovery")
  }
  @debug.assert_eq(adopted.text, "remote edit")
  @debug.assert_eq(recovery.text, "my concurrent edit")
  @debug.assert_eq(recovery.account(), None)
}

///|
async test "Paused outcomes cover DocumentTooLarge and RevisionLimitReached" {
  let acc = test_account("acc-1")
  let id1 = test_id("1")
  let storage1 = FakeStorage()
  seed_synced_doc(storage1, acc, id1, "small")
  let transport1 = FakeTransport(account=Resolved(acc, "Alice"))
  transport1.deliver_overrides[id1] = DocumentTooLarge
  guard Runner::open(storage=storage1, transport=transport1, ids=test_ids())
    is Ok((runner1, _)) else {
    fail("expected Ok")
  }
  let r1 = runner1.apply((ws, _ids) => {
    ws.edit(id1, "too big", test_time(2000.0))
  })
  @debug.assert_eq(r1.outcome, NeedsAttention)
  assert_true(
    r1.attention is [Paused(id=pid, reason=DocumentTooLarge)] && pid == id1,
  )

  let id2 = test_id("2")
  let storage2 = FakeStorage()
  seed_synced_doc(storage2, acc, id2, "at limit", rev=9007199254740991.0)
  let transport2 = FakeTransport(account=Resolved(acc, "Alice"))
  guard Runner::open(storage=storage2, transport=transport2, ids=test_ids())
    is Ok((runner2, _)) else {
    fail("expected Ok")
  }
  let r2 = runner2.apply((ws, _ids) => {
    ws.edit(id2, "one more", test_time(2000.0))
  })
  @debug.assert_eq(r2.outcome, NeedsAttention)
  assert_true(
    r2.attention is [Paused(id=pid2, reason=RevisionLimitReached)] &&
    pid2 == id2,
  )
}

///|
async test "AccountChanged halts transport without re-resolving while flushing local save" {
  let acc = test_account("acc-1")
  let id = test_id("1")

  // 1. AccountChanged on Discover
  let storage1 = FakeStorage()
  let transport1 = FakeTransport(account=Resolved(acc, "Alice"))
  transport1.discover_result = AccountChanged
  guard Runner::open(storage=storage1, transport=transport1, ids=test_ids())
    is Ok((_, r1)) else {
    fail("expected Ok")
  }
  @debug.assert_eq(r1.outcome, AccountChanged(acc))
  @debug.assert_eq(transport1.resolve_calls, 1)

  // 2. AccountChanged on FetchRemote
  let storage2 = FakeStorage()
  seed_synced_doc(storage2, acc, id, "v1")
  let transport2 = FakeTransport(account=Resolved(acc, "Alice"), entries=[
    Present(id, test_rev(2.0), "v2", test_time(2000.0), path=None),
  ])
  transport2.remote_docs[id] = AccountChanged
  guard Runner::open(storage=storage2, transport=transport2, ids=test_ids())
    is Ok((_, r2)) else {
    fail("expected Ok")
  }
  @debug.assert_eq(r2.outcome, AccountChanged(acc))
  @debug.assert_eq(transport2.resolve_calls, 1)

  // 3. AccountChanged on Deliver: must still store that the change was dropped
  let storage3 = FakeStorage()
  seed_synced_doc(storage3, acc, id, "base")
  let transport3 = FakeTransport(account=Resolved(acc, "Alice"))
  guard Runner::open(storage=storage3, transport=transport3, ids=test_ids())
    is Ok((runner3, _)) else {
    fail("expected Ok")
  }
  transport3.deliver_overrides[id] = AccountChanged
  let r3 = runner3.apply((ws, _ids) => ws.edit(id, "edited", test_time(2000.0)))
  @debug.assert_eq(r3.outcome, AccountChanged(acc))
  @debug.assert_eq(transport3.resolve_calls, 1)
  guard runner3.workspace().find(id) is Some(doc3) else { fail("missing doc3") }
  assert_true(doc3.save_state() is Saved)
  let persisted = storage3.decoded_doc(@core.replica_storage_key(acc, id))
  assert_true(
    persisted
    is Some({ text: "edited", replica: Some({ pending: None, .. }), .. }),
  )
}

///|
async test "tombstone delivery failure surfaces RetryWait even though hidden from visible_docs" {
  let acc = test_account("acc-1")
  let id = test_id("1")
  let storage = FakeStorage()
  seed_synced_doc(storage, acc, id, "to delete")
  let transport = FakeTransport(account=Resolved(acc, "Alice"))
  guard Runner::open(storage~, transport~, ids=test_ids()) is Ok((runner, _)) else {
    fail("expected Ok")
  }
  transport.deliver_overrides[id] = Unavailable
  let report = runner.apply((ws, ids) => ws.delete(id, ids~))
  @debug.assert_eq(runner.workspace().visible_docs(), [])
  @debug.assert_eq(report.outcome, NeedsAttention)
  @debug.assert_eq(report.attention, [RetryWait(id~)])
}

///|
async test "documents owned by another account do not pollute active account attention" {
  let acc_a = test_account("acc-a")
  let acc_b = test_account("acc-b")
  let id_a = test_id("1")
  let id_b = test_id("2")
  let storage = FakeStorage()
  seed_synced_doc(storage, acc_a, id_a, "v1 a")
  seed_synced_doc(storage, acc_b, id_b, "v1 b")

  // Leave acc_a's doc in durable RetryWait(Some(op))
  let offline_a = FakeTransport(account=Resolved(acc_a, "Alice"))
  offline_a.deliver_overrides[id_a] = Unavailable
  guard Runner::open(storage~, transport=offline_a, ids=test_ids())
    is Ok((ra, _)) else {
    fail("expected Ok")
  }
  let _ = ra.apply((ws, _ids) => ws.edit(id_a, "dirty a", test_time(2000.0)))

  // Opening as acc_b must ignore acc_a's doc and report Synced
  let transport_b = FakeTransport(account=Resolved(acc_b, "Bob"))
  guard Runner::open(storage~, transport=transport_b, ids=test_ids())
    is Ok((_, report)) else {
    fail("expected Ok")
  }
  @debug.assert_eq(report.outcome, Synced)
  @debug.assert_eq(report.attention, [])
}

///|
async test "storage open failure, session outcomes, remote open, logout, and step limit" {
  let acc = test_account("acc-1")
  let id = test_id("1")
  let t1 = test_time(1000.0)

  // Storage open failure
  let bad_storage = FakeStorage(open_failure=StorageUnavailable)
  let transport = FakeTransport(account=Resolved(acc, "Alice"))
  @debug.assert_eq(
    Runner::open(storage=bad_storage, transport~, ids=test_ids()).map(_ => ()),
    Err(StorageUnavailable),
  )

  // SignedOut
  let t_signed_out = FakeTransport(account=SignedOut)
  guard Runner::open(
      storage=FakeStorage(),
      transport=t_signed_out,
      ids=test_ids(),
    )
    is Ok((_, r_out)) else {
    fail("expected Ok")
  }
  @debug.assert_eq(r_out.outcome, SignedOut)

  // SessionUnavailable
  let t_unavail = FakeTransport(account=AccountUnavailable)
  guard Runner::open(storage=FakeStorage(), transport=t_unavail, ids=test_ids())
    is Ok((_, r_unavail)) else {
    fail("expected Ok")
  }
  @debug.assert_eq(r_unavail.outcome, SessionUnavailable)

  // CatalogUnavailable
  let t_cat = FakeTransport(account=Resolved(acc, "Alice"))
  t_cat.discover_result = Unavailable
  guard Runner::open(storage=FakeStorage(), transport=t_cat, ids=test_ids())
    is Ok((_, r_cat)) else {
    fail("expected Ok")
  }
  @debug.assert_eq(r_cat.outcome, CatalogUnavailable)

  // SaveFailed
  let s_fail = FakeStorage()
  seed_synced_doc(s_fail, acc, id, "v1")
  let t_ok = FakeTransport(account=Resolved(acc, "Alice"))
  guard Runner::open(storage=s_fail, transport=t_ok, ids=test_ids())
    is Ok((runner_sf, _)) else {
    fail("expected Ok")
  }
  s_fail.fail_save = true
  let r_sf = runner_sf.apply((ws, _ids) => ws.edit(id, "v2", test_time(2000.0)))
  @debug.assert_eq(r_sf.outcome, NeedsAttention)
  @debug.assert_eq(r_sf.attention, [SaveFailed(id~)])

  // RemoteOpen failure then success
  let remote_id = test_id("9")
  let t_ro = FakeTransport(account=Resolved(acc, "Alice"), entries=[
    Present(remote_id, test_rev(1.0), "remote body", t1, path=None),
  ])
  t_ro.remote_docs[remote_id] = Unavailable
  guard Runner::open(storage=FakeStorage(), transport=t_ro, ids=test_ids())
    is Ok((runner_ro, _)) else {
    fail("expected Ok")
  }
  let ro_fail = runner_ro.apply((ws, _ids) => ws.open_remote(remote_id))
  @debug.assert_eq(ro_fail.outcome, NeedsAttention)
  @debug.assert_eq(ro_fail.attention, [RemoteOpenFailed(id=remote_id)])
  t_ro.remote_docs[remote_id] = Found(
    Present(test_rev(1.0), "remote body", t1, path=None),
  )
  let ro_ok = runner_ro.apply((ws, _ids) => ws.open_remote(remote_id))
  @debug.assert_eq(ro_ok.outcome, Synced)
  assert_true(
    ro_ok.events.iter().any(e => e is RemoteOpened(rid) && rid == remote_id),
  )

  // Logout failure then success
  t_ro.sign_out_ok = false
  let lo_fail = runner_ro.apply((ws, _ids) => ws.begin_logout())
  @debug.assert_eq(lo_fail.outcome, SignOutFailed)
  t_ro.sign_out_ok = true
  let lo_ok = runner_ro.apply((ws, _ids) => ws.begin_logout())
  @debug.assert_eq(lo_ok.outcome, SignedOut)

  // StepLimitExceeded on pathological OperationRejected loop
  let s_loop = FakeStorage()
  seed_synced_doc(s_loop, acc, id, "base")
  let t_loop = FakeTransport(account=Resolved(acc, "Alice"))
  guard Runner::open(
      storage=s_loop,
      transport=t_loop,
      ids=test_ids(),
      max_steps=6,
    )
    is Ok((runner_loop, _)) else {
    fail("expected Ok")
  }
  t_loop.deliver_overrides[id] = OperationRejected
  let r_loop = runner_loop.apply((ws, _ids) => {
    ws.edit(id, "edited", test_time(2000.0))
  })
  @debug.assert_eq(r_loop.outcome, StepLimitExceeded)
  @debug.assert_eq(r_loop.steps, 6)
}

///|
async test "attention items are deterministically sorted by DocumentId across multiple docs" {
  let acc = test_account("acc-1")
  let id_c = test_id("3")
  let id_a = test_id("1")
  let id_b = test_id("2")
  let t2 = test_time(2000.0)
  let rem_a : @protocol.RemoteDocument = Present(
    test_rev(2.0),
    "new a",
    t2,
    path=None,
  )
  let rem_c : @protocol.RemoteDocument = Deleted(test_rev(2.0))
  let storage = FakeStorage()
  seed_synced_doc(storage, acc, id_c, "base c")
  seed_synced_doc(storage, acc, id_a, "clean a")
  seed_synced_doc(storage, acc, id_b, "base b")

  // Stage offline edits for id_b and id_c so reopening triggers deliveries on both.
  let offline = FakeTransport(account=Resolved(acc, "Alice"))
  offline.deliver_overrides[id_b] = Unavailable
  offline.deliver_overrides[id_c] = Unavailable
  guard Runner::open(storage~, transport=offline, ids=test_ids()) is Ok((r0, _)) else {
    fail("expected Ok")
  }
  let _ = r0.apply((ws, _ids) => ws.edit(id_b, "big b", t2))
  let _ = r0.apply((ws, _ids) => ws.edit(id_c, "local c", t2))

  let transport = FakeTransport(account=Resolved(acc, "Alice"), entries=[
    Present(id_a, test_rev(2.0), "new a", t2, path=None),
  ])
  transport.remote_docs[id_a] = Found(rem_a)
  transport.deliver_overrides[id_b] = DocumentTooLarge
  transport.deliver_overrides[id_c] = RevisionConflict
  transport.remote_docs[id_c] = Found(rem_c)
  guard Runner::open(storage~, transport~, ids=test_ids()) is Ok((_, report)) else {
    fail("expected Ok")
  }
  @debug.assert_eq(report.outcome, NeedsAttention)
  assert_true(
    report.attention
    is [
      UpdateAvailable(id=a, remote=ra),
      Paused(id=b, reason=DocumentTooLarge),
      Diverged(id=c, remote=rc),
    ] &&
    a == id_a &&
    ra == rem_a &&
    b == id_b &&
    c == id_c &&
    rc == rem_c,
  )
}

///|
async test "create_doc auto-flushes and link_to_account syncs to remote" {
  let acc = test_account("acc-1")
  let id = test_id("5")
  let t1 = test_time(1000.0)
  let storage = FakeStorage()
  let transport = FakeTransport(account=Resolved(acc, "Alice"), next_rev=1.0)
  guard Runner::open(storage~, transport~, ids=test_ids()) is Ok((runner, _)) else {
    fail("expected Ok")
  }
  let created = runner.apply((ws, _ids) => {
    ws.create_doc(id, "fresh note", t1).unwrap()
  })
  @debug.assert_eq(created.outcome, Synced)
  @debug.assert_eq(transport.deliver_calls, 0)
  assert_true(storage.decoded_doc(@core.local_storage_key(id)) is Some(_))

  let linked = runner.apply((ws, ids) => ws.link_to_account(id, ids~))
  @debug.assert_eq(linked.outcome, Synced)
  @debug.assert_eq(transport.deliver_calls, 1)
  assert_true(storage.decoded_doc(@core.local_storage_key(id)) is None)
  guard storage.decoded_doc(@core.replica_storage_key(acc, id)) is Some(doc) else {
    fail("missing promoted replica")
  }
  @debug.assert_eq(doc.text, "fresh note")
  @debug.assert_eq(
    doc.replica.unwrap().baseline.revision(),
    Some(test_rev(1.0)),
  )
}

///|
async test "editing one document does not implicitly retry SaveFailed on another document" {
  let acc = test_account("acc-1")
  let id_a = test_id("1")
  let id_b = test_id("2")
  let storage = FakeStorage()
  seed_synced_doc(storage, acc, id_a, "a1")
  seed_synced_doc(storage, acc, id_b, "b1")
  let transport = FakeTransport(account=Resolved(acc, "Alice"), next_rev=2.0)
  guard Runner::open(storage~, transport~, ids=test_ids()) is Ok((runner, _)) else {
    fail("expected Ok")
  }
  storage.fail_save = true
  let r1 = runner.apply((ws, _ids) => ws.edit(id_a, "a2", test_time(2000.0)))
  @debug.assert_eq(r1.outcome, NeedsAttention)
  @debug.assert_eq(r1.attention, [SaveFailed(id=id_a)])

  // Re-enable storage and edit only id_b: id_a should not be implicitly retried.
  storage.fail_save = false
  storage.saved_ids.clear()
  let r2 = runner.apply((ws, _ids) => ws.edit(id_b, "b2", test_time(3000.0)))
  @debug.assert_eq(r2.outcome, NeedsAttention)
  @debug.assert_eq(r2.attention, [SaveFailed(id=id_a)])
  assert_false(storage.saved_ids.contains(id_a))
  assert_true(storage.saved_ids.contains(id_b))
}

///|
async test "halted runner retains AccountChanged and StepLimitExceeded across subsequent apply calls" {
  let acc = test_account("acc-1")
  let id = test_id("1")

  // 1. AccountChanged during open -> subsequent apply(edit) keeps reporting AccountChanged with 0 deliveries.
  let s1 = FakeStorage()
  seed_synced_doc(s1, acc, id, "v1")
  let t1 = FakeTransport(account=Resolved(acc, "Alice"))
  t1.discover_result = AccountChanged
  guard Runner::open(storage=s1, transport=t1, ids=test_ids())
    is Ok((r1, open_rep)) else {
    fail("expected Ok")
  }
  @debug.assert_eq(open_rep.outcome, AccountChanged(acc))
  let edit_rep = r1.apply((ws, _ids) => ws.edit(id, "v2", test_time(2000.0)))
  @debug.assert_eq(edit_rep.outcome, AccountChanged(acc))
  @debug.assert_eq(t1.deliver_calls, 0)
  @debug.assert_eq(t1.resolve_calls, 1)

  // 2. StepLimitExceeded -> subsequent no-op apply keeps reporting StepLimitExceeded.
  let s2 = FakeStorage()
  seed_synced_doc(s2, acc, id, "base")
  let t2 = FakeTransport(account=Resolved(acc, "Alice"))
  guard Runner::open(storage=s2, transport=t2, ids=test_ids(), max_steps=6)
    is Ok((r2, _)) else {
    fail("expected Ok")
  }
  t2.deliver_overrides[id] = OperationRejected
  let loop_rep = r2.apply((ws, _ids) => ws.edit(id, "edited", test_time(2000.0)))
  @debug.assert_eq(loop_rep.outcome, StepLimitExceeded)
  let noop_rep = r2.apply((ws, _ids) => @core.Transition::pure(ws))
  @debug.assert_eq(noop_rep.outcome, StepLimitExceeded)
}

///|
async test "remote update fetch failure surfaces FetchFailed instead of Synced" {
  let acc = test_account("acc-1")
  let id = test_id("1")
  let storage = FakeStorage()
  seed_synced_doc(storage, acc, id, "v1")

  let transport = FakeTransport(account=Resolved(acc, "Alice"), entries=[
    Present(id, test_rev(2.0), "v2", test_time(2000.0), path=None),
  ])
  transport.remote_docs[id] = Unavailable
  guard Runner::open(storage~, transport~, ids=test_ids()) is Ok((_, report)) else {
    fail("expected Ok")
  }
  @debug.assert_eq(report.outcome, NeedsAttention)
  @debug.assert_eq(report.attention, [
    FetchFailed(id~, remote_revision=test_rev(2.0)),
  ])
}

///|
async test "SaveFailed on account-linked doc is reported even when SessionUnavailable" {
  let acc = test_account("acc-1")
  let id = test_id("1")
  let storage = FakeStorage()
  seed_synced_doc(storage, acc, id, "v1")

  let transport = FakeTransport(account=AccountUnavailable)
  guard Runner::open(storage~, transport~, ids=test_ids())
    is Ok((runner, open_rep)) else {
    fail("expected Ok")
  }
  @debug.assert_eq(open_rep.outcome, SessionUnavailable)
  storage.fail_save = true
  let edit_rep = runner.apply((ws, _ids) => ws.edit(id, "v2", test_time(2000.0)))
  @debug.assert_eq(edit_rep.outcome, SessionUnavailable)
  @debug.assert_eq(edit_rep.attention, [SaveFailed(id~)])
}

///|
async test "local delete_doc failure and synced DeleteSaveFailed surface DeleteFailed" {
  let acc = test_account("acc-1")
  let local_id = test_id("7")
  let synced_id = test_id("8")
  let storage = FakeStorage()
  seed_synced_doc(storage, acc, synced_id, "synced")
  let transport = FakeTransport(account=Resolved(acc, "Alice"))
  guard Runner::open(storage~, transport~, ids=test_ids()) is Ok((runner, _)) else {
    fail("expected Ok")
  }
  let _ = runner.apply((ws, _ids) => {
    ws.create_doc(local_id, "local only", test_time(1000.0)).unwrap()
  })

  // 1. Local delete_doc failure -> DeleteCompleted(id, false) -> DeleteFailed
  storage.fail_delete = true
  let local_del = runner.apply((ws, ids) => ws.delete(local_id, ids~))
  @debug.assert_eq(local_del.outcome, NeedsAttention)
  @debug.assert_eq(local_del.attention, [DeleteFailed(id=local_id)])
  storage.fail_delete = false

  // 2. Synced tombstone save failure -> DeleteSaveFailed(id) -> DeleteFailed
  storage.fail_save = true
  let synced_del = runner.apply((ws, ids) => ws.delete(synced_id, ids~))
  @debug.assert_eq(synced_del.outcome, NeedsAttention)
  @debug.assert_eq(synced_del.attention, [DeleteFailed(id=synced_id)])
}

///|
async test "Runner::open flush_all retries a transient save failure during startup sync" {
  let acc = test_account("acc-1")
  let id = test_id("1")
  let storage = FakeStorage()
  seed_synced_doc(storage, acc, id, "v1")

  // Stage an offline WAL edit so reopening delivers and persists the acknowledged baseline.
  let offline = FakeTransport(account=Resolved(acc, "Alice"))
  offline.deliver_overrides[id] = Unavailable
  guard Runner::open(storage~, transport=offline, ids=test_ids()) is Ok((r0, _)) else {
    fail("expected Ok")
  }
  let _ = r0.apply((ws, _ids) => ws.edit(id, "v2", test_time(2000.0)))

  // Fail the first save_doc during open (post-ack persistence); trailing flush_all must retry and succeed.
  storage.fail_saves_remaining = 1
  storage.saved_ids.clear()
  let online = FakeTransport(account=Resolved(acc, "Alice"), next_rev=2.0)
  guard Runner::open(storage~, transport=online, ids=test_ids())
    is Ok((runner, report)) else {
    fail("expected Ok")
  }
  @debug.assert_eq(report.outcome, Synced)
  @debug.assert_eq(report.attention, [])
  @debug.assert_eq(storage.saved_ids.length(), 2)
  guard runner.workspace().find(id) is Some(doc) else { fail("missing doc") }
  assert_true(doc.save_state() is Saved)
  @debug.assert_eq(doc.baseline().revision(), Some(test_rev(2.0)))
}
