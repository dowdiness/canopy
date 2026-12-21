///|
extern "js" fn install_test_fetch(
  receipt : String,
  first : String,
  second : String,
  partial : String,
) -> Unit =
  #| (receipt, first, second, partial) => {
  #|   globalThis.__syncStoreTestFetch = globalThis.fetch;
  #|   globalThis.fetch = async url => {
  #|     const request = new URL(String(url));
  #|     if (request.hostname === "discovery.test") {
  #|       return new Response(request.search ? second : first, { status: 200 });
  #|     }
  #|     const body = request.hostname === "delivery.test" ? receipt : partial;
  #|     return new Response(
  #|       new ReadableStream({
  #|         start(controller) {
  #|           controller.enqueue(new TextEncoder().encode(body));
  #|           controller.error(new Error("interrupted response"));
  #|         },
  #|       }),
  #|       { status: 200 },
  #|     );
  #|   };
  #| }

///|
extern "js" fn restore_fetch() -> Unit =
  #| () => {
  #|   globalThis.fetch = globalThis.__syncStoreTestFetch;
  #|   delete globalThis.__syncStoreTestFetch;
  #| }

///|
test "account response decodes identity and distinguishes signed out from unavailable" {
  guard decode_account_result(200, "{\"id\":\"account\",\"name\":\"Writer\"}")
    is @core.AccountResult::Resolved(id, "Writer") else {
    fail("resolved account")
  }
  assert_eq(id.value(), "account")
  assert_true(decode_account_result(401, "") is @core.AccountResult::SignedOut)
  assert_true(
    decode_account_result(503, "") is @core.AccountResult::AccountUnavailable,
  )
  assert_true(
    decode_account_result(200, "{\"id\":\"\",\"name\":\"Writer\"}")
    is @core.AccountResult::AccountUnavailable,
  )
}

///|
async test "FetchTransport completes pagination and rejects interrupted bodies" {
  let first_id = "10000000-0000-4000-8000-000000000001"
  let second_id = "10000000-0000-4000-8000-000000000002"
  install_test_fetch(
    "{\"id\":\"\{first_id}\",\"operationId\":\"20000000-0000-4000-8000-000000000002\",\"revision\":1}",
    "{\"documents\":[{\"id\":\"\{first_id}\",\"revision\":1,\"deleted\":false,\"preview\":\"First\",\"changedAt\":1}],\"next\":\"\{first_id}\"}",
    "{\"documents\":[{\"id\":\"\{second_id}\",\"revision\":2,\"deleted\":false,\"preview\":\"Second\",\"changedAt\":2}],\"next\":null}",
    "{\"documents\":[{\"id\":\"\{first_id}\",\"revision\":1,\"deleted\":false,\"preview\":\"Partial\",\"changedAt\":1}],\"next\":null}",
  )
  defer restore_fetch()
  let account = @protocol.AccountId::parse("account") catch {
    _ => abort("valid account")
  }
  let doc_id = @protocol.DocumentId::parse(first_id) catch {
    _ => abort("valid doc id")
  }
  let op_id = @protocol.OperationId::parse(
    "20000000-0000-4000-8000-000000000002",
  ) catch {
    _ => abort("valid op id")
  }
  let pending : @protocol.PendingOp = {
    id: op_id,
    base_revision: @protocol.BaseRevision::zero(),
    content: Save(
      "exact text",
      @protocol.ChangeTime::parse(0.0) catch {
        _ => abort("valid time")
      },
    ),
  }
  let discovery_transport = FetchTransport(
    origin="https://discovery.test",
    account_header="X-Test-Account",
  )
  guard @core.TransportDriver::discover(discovery_transport, account)
    is @core.DiscoveryResult::Discovered(entries) else {
    fail("discovered documents")
  }
  assert_eq(entries.length(), 2)
  assert_eq(entries[0].document_id().value(), first_id)
  assert_eq(entries[1].document_id().value(), second_id)

  let delivery_transport = FetchTransport(
    origin="https://delivery.test",
    account_header="X-Test-Account",
  )
  assert_eq(
    @core.TransportDriver::deliver(delivery_transport, account, doc_id, pending),
    @core.DeliveryResult::Unavailable,
  )

  let interrupted_transport = FetchTransport(
    origin="https://interrupted.test",
    account_header="X-Test-Account",
  )
  assert_eq(
    @core.TransportDriver::discover(interrupted_transport, account),
    @core.DiscoveryResult::Unavailable,
  )
}

///|
extern "js" fn install_test_idb(fail_key : String) -> Unit =
  #| failKey => {
  #|   globalThis.__syncStoreTestIdb = globalThis.indexedDB;
  #|   const stores = new Map();
  #|   let currentVersion = 0;
  #|   globalThis.indexedDB = {
  #|     open(_name, version) {
  #|       const req = {};
  #|       queueMicrotask(() => {
  #|         const db = {
  #|           objectStoreNames: { contains: s => stores.has(s) },
  #|           createObjectStore: s => { stores.set(s, new Map()); },
  #|           deleteObjectStore: s => { stores.delete(s); },
  #|           close: () => {},
  #|           transaction(storeName, _mode) {
  #|             const live = stores.get(storeName);
  #|             const staged = new Map(live);
  #|             let aborted = false;
  #|             const tx = {
  #|               abort() { aborted = true; queueMicrotask(() => tx.onabort?.()); },
  #|               objectStore() {
  #|                 return {
  #|                   put(val, key) {
  #|                     if (failKey && key === failKey) throw new Error("QuotaExceededError");
  #|                     staged.set(key, val);
  #|                   },
  #|                   delete(key) { staged.delete(key); },
  #|                   get(key) {
  #|                     const getReq = {};
  #|                     queueMicrotask(() => {
  #|                       getReq.result = live.get(key);
  #|                       getReq.onsuccess?.();
  #|                     });
  #|                     return getReq;
  #|                   },
  #|                   openCursor() {
  #|                     const entries = Array.from(live.entries());
  #|                     let idx = 0;
  #|                     const cur = {};
  #|                     const step = () => {
  #|                       if (idx >= entries.length) { cur.result = null; cur.onsuccess?.(); return; }
  #|                       const [key, value] = entries[idx++];
  #|                       cur.result = { key, value, continue: () => queueMicrotask(step) };
  #|                       cur.onsuccess?.();
  #|                     };
  #|                     queueMicrotask(step);
  #|                     return cur;
  #|                   },
  #|                 };
  #|               },
  #|             };
  #|             queueMicrotask(() => queueMicrotask(() => {
  #|               if (aborted) return;
  #|               live.clear();
  #|               for (const [k, v] of staged.entries()) live.set(k, v);
  #|               tx.oncomplete?.();
  #|             }));
  #|             return tx;
  #|           },
  #|         };
  #|         req.result = db;
  #|         if (version > currentVersion) {
  #|           const oldVersion = currentVersion;
  #|           currentVersion = version;
  #|           req.onupgradeneeded?.({ oldVersion });
  #|         }
  #|         req.onsuccess?.();
  #|       });
  #|       return req;
  #|     },
  #|   };
  #| }

///|
extern "js" fn restore_idb() -> Unit =
  #| () => {
  #|   globalThis.indexedDB = globalThis.__syncStoreTestIdb;
  #|   delete globalThis.__syncStoreTestIdb;
  #| }

///|
async test "IndexedDbStorage mutates atomically, rolls back failed commit_fork, and preserves data on default upgrade" {
  let id1 = @protocol.DocumentId::parse("10000000-0000-4000-8000-000000000011") catch {
    _ => abort("valid id1")
  }
  let id2 = @protocol.DocumentId::parse("10000000-0000-4000-8000-000000000012") catch {
    _ => abort("valid id2")
  }
  let acc = @protocol.AccountId::parse("acct-1") catch {
    _ => abort("valid acc")
  }
  let t1 = @protocol.ChangeTime::parse(100.0) catch { _ => abort("valid t1") }
  let rev1 = @protocol.SavedRevision::parse(1.0) catch {
    _ => abort("valid rev1")
  }
  let orig_local = @core.Doc::stored_replica(
    id1,
    acc,
    "local edit",
    t1,
    baseline=Present(rev1, "v1", t1),
  )
  let recovery = @core.Doc::stored_local(id2, "local edit", t1)
  let adopted = @core.Doc::stored_replica(
    id1,
    acc,
    "server v2",
    t1,
    baseline=Present(rev1, "server v2", t1),
  )

  // Fail writes to recovery key to verify commit_fork rolls back adopted write too
  install_test_idb(@core.doc_storage_key(recovery))
  defer restore_idb()
  let storage_v1 = IndexedDbStorage(db_name="test-db")
  assert_true(@core.StorageDriver::save_doc(storage_v1, orig_local))
  assert_false(@core.StorageDriver::commit_fork(storage_v1, recovery, adopted))

  // Upgrading from v1 -> v2 with default reset_before_version=0 preserves orig_local intact
  let storage_v2 = IndexedDbStorage(db_name="test-db", db_version=2)
  guard @core.StorageDriver::open(storage_v2) is Ok(docs) else {
    fail("expected open ok")
  }
  assert_eq(docs.length(), 1)
  assert_eq(docs[0].id, id1)
  assert_eq(docs[0].text, "local edit")

  // Generic get_entry / put_entry coexist cleanly with document records
  assert_eq(storage_v2.get_entry("editing-document"), None)
  assert_true(storage_v2.put_entry("editing-document", id1.value()))
  assert_eq(storage_v2.get_entry("editing-document"), Some(id1.value()))
  guard @core.StorageDriver::open(storage_v2) is Ok(docs_after) else {
    fail("expected open ok after put_entry")
  }
  assert_eq(docs_after.length(), 1)
}
