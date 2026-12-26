///|
test "local and replica documents round-trip through storage codec" {
  let id = DocumentId::parse("10000000-0000-4000-8000-000000000001")
  let acc = AccountId::parse("acc/with/slash")
  let op_id = OperationId::parse("20000000-0000-4000-8000-000000000001")
  let rev = SavedRevision::parse(2.0)
  let t = ChangeTime::parse(1700000000000.0)

  let local_doc : Doc = {
    id,
    text: "local body",
    saved_text: Some("local body"),
    changed_at: t,
    replica: None,
    save: Saved,
    lifecycle: Live,
    edit_seq: 0,
  }
  let local_key = doc_storage_key(local_doc)
  assert_eq(local_key, local_storage_key(id))
  assert_eq(
    decode_storage_entry(local_key, encode_doc(local_doc)),
    Some(local_doc),
  )
  assert_eq(
    decode_storage_entry(replica_storage_key(acc, id), encode_doc(local_doc)),
    None,
  )

  let pending : PendingOp = {
    id: op_id,
    base_revision: BaseRevision::from_saved(rev).unwrap(),
    content: Save("edited body", t),
  }
  let replica_doc : Doc = {
    id,
    text: "edited body",
    saved_text: Some("edited body"),
    changed_at: t,
    replica: Some({
      account: acc,
      baseline: Present(rev, "base body", t),
      phase: Sending(pending),
    }),
    save: Saved,
    lifecycle: Live,
    edit_seq: 0,
  }
  let rep_key = doc_storage_key(replica_doc)
  let decoded = decode_storage_entry(rep_key, encode_doc(replica_doc)).unwrap()
  assert_eq(decoded.text, "edited body")
  assert_eq(decoded.sync_phase(), Some(RetryWait(Some(pending))))

  let tombstone : Doc = {
    ..replica_doc,
    lifecycle: DeletingLocal,
    replica: Some({
      account: acc,
      baseline: Present(rev, "base body", t),
      phase: Staging({
        id: op_id,
        base_revision: BaseRevision::from_saved(rev).unwrap(),
        content: Delete,
      }),
    }),
  }
  let decoded_tomb = decode_storage_entry(rep_key, encode_doc(tombstone)).unwrap()
  assert_true(decoded_tomb.is_tombstone())
  assert_eq(
    decoded_tomb.sync_phase(),
    Some(
      RetryWait(
        Some({
          id: op_id,
          base_revision: BaseRevision::from_saved(rev).unwrap(),
          content: Delete,
        }),
      ),
    ),
  )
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
  let deleting : Doc = {
    ..Doc::stored_replica(
      id,
      account,
      "a\n\"界\"",
      t1,
      baseline~,
      phase=RetryWait(Some({ ..save, content: Delete, })),
    ),
    lifecycle: Tombstone,
  }
  let records = [
    (
      (
        #|["Local",{"id":"11111111-1111-4111-8111-111111111111","text":"local","changed_at":1700000000000}]
      ),
      Doc::stored_local(id, "local", t1),
    ),
    (
      (
        #|["Synced",{"id":"11111111-1111-4111-8111-111111111111","text":"a\n\"界\"","changed_at":1700000000000,"deleting":false,"replica":{"account":"user-1","baseline":["Present",3,"a\n\"界\"",1700000000000]}}]
      ),
      Doc::stored_replica(id, account, "a\n\"界\"", t1, baseline~),
    ),
    (
      (
        #|["Synced",{"id":"11111111-1111-4111-8111-111111111111","text":"edited","changed_at":1700000005000,"deleting":false,"replica":{"account":"user-1","baseline":["Present",3,"a\n\"界\"",1700000000000],"pending":{"id":"20000000-0000-4000-8000-000000000001","base_revision":3,"content":["Save","edited",1700000005000]}}}]
      ),
      Doc::stored_replica(
        id,
        account,
        "edited",
        t2,
        baseline~,
        phase=RetryWait(Some(save)),
      ),
    ),
    (
      (
        #|["Synced",{"id":"11111111-1111-4111-8111-111111111111","text":"edited","changed_at":1700000005000,"deleting":false,"replica":{"account":"user-1","baseline":"Missing","pending":{"id":"20000000-0000-4000-8000-000000000001","base_revision":0,"content":["Save","edited",1700000005000]}}}]
      ),
      Doc::stored_replica(
        id,
        account,
        "edited",
        t2,
        phase=RetryWait(Some({ ..save, base_revision: BaseRevision::zero(), })),
      ),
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
