///|
test "stored documents survive the storage codec" {
  let id = test_id("1")
  let account = AccountId::parse("acc/with/slash")
  let time = test_time(1700000000000.0)
  let edited = test_time(1700000005000.0)
  let baseline : Baseline = Present(test_rev(2.0), "base body", time)
  let pending : PendingOp = {
    id: OperationId::parse("20000000-0000-4000-8000-000000000001"),
    base_revision: BaseRevision::parse(2.0),
    content: Save("edited body", edited),
  }
  let local_only = StoredDoc::on_device(id, "local body", time)
  assert_eq(doc_storage_key(local_only), local_storage_key(id))
  let docs = [
    local_only,
    StoredDoc::of_account(id, account, "base body", time, baseline~),
    StoredDoc::of_account(
      id,
      account,
      "edited body",
      edited,
      baseline~,
      pending~,
    ),
    StoredDoc::of_account(
      id,
      account,
      "base body",
      time,
      baseline~,
      pending={ ..pending, content: Delete, },
      deleting=true,
    ),
  ]
  for doc in docs {
    let key = doc_storage_key(doc)
    assert_eq(decode_storage_entry(key, encode_doc(doc)), Some(doc))
    assert_eq(decode_storage_entry("doc/bad", encode_doc(doc)), None)
  }
  assert_eq(decode_storage_entry("doc/bad", "{}"), None)
}

///|
/// Browsers keep these records across releases. One that no longer decodes is a
/// document that disappears from the screen, so the text here is what an earlier
/// release wrote, not what this code writes.
test "records that earlier releases stored still decode" {
  let id = test_id("1")
  let account = test_account("user-1")
  let t1 = test_time(1700000000000.0)
  let t2 = test_time(1700000005000.0)
  let baseline : Baseline = Present(test_rev(3.0), "a\n\"界\"", t1)
  let save : PendingOp = {
    id: OperationId::parse("20000000-0000-4000-8000-000000000001"),
    base_revision: BaseRevision::parse(3.0),
    content: Save("edited", t2),
  }
  let deleting = StoredDoc::of_account(
    id,
    account,
    "a\n\"界\"",
    t1,
    baseline~,
    pending={ ..save, content: Delete, },
    deleting=true,
  )
  let records = [
    (
      (
        #|["Local",{"id":"11111111-1111-4111-8111-111111111111","text":"local","changed_at":1700000000000}]
      ),
      StoredDoc::on_device(id, "local", t1),
    ),
    (
      (
        #|["Synced",{"id":"11111111-1111-4111-8111-111111111111","text":"a\n\"界\"","changed_at":1700000000000,"deleting":false,"replica":{"account":"user-1","baseline":["Present",3,"a\n\"界\"",1700000000000]}}]
      ),
      StoredDoc::of_account(id, account, "a\n\"界\"", t1, baseline~),
    ),
    (
      (
        #|["Synced",{"id":"11111111-1111-4111-8111-111111111111","text":"edited","changed_at":1700000005000,"deleting":false,"replica":{"account":"user-1","baseline":["Present",3,"a\n\"界\"",1700000000000],"pending":{"id":"20000000-0000-4000-8000-000000000001","base_revision":3,"content":["Save","edited",1700000005000]}}}]
      ),
      StoredDoc::of_account(id, account, "edited", t2, baseline~, pending=save),
    ),
    (
      (
        #|["Synced",{"id":"11111111-1111-4111-8111-111111111111","text":"edited","changed_at":1700000005000,"deleting":false,"replica":{"account":"user-1","baseline":"Missing","pending":{"id":"20000000-0000-4000-8000-000000000001","base_revision":0,"content":["Save","edited",1700000005000]}}}]
      ),
      StoredDoc::of_account(id, account, "edited", t2, pending={
        ..save,
        base_revision: BaseRevision::zero(),
      }),
    ),
    (
      (
        #|["Synced",{"id":"11111111-1111-4111-8111-111111111111","text":"a\n\"界\"","changed_at":1700000000000,"deleting":true,"replica":{"account":"user-1","baseline":["Present",3,"a\n\"界\"",1700000000000],"pending":{"id":"20000000-0000-4000-8000-000000000001","base_revision":3,"content":"Delete"}}}]
      ),
      deleting,
    ),
  ]
  for record in records {
    let (stored, document) = record
    assert_eq(
      decode_storage_entry(doc_storage_key(document), stored),
      Some(document),
    )
  }
}
