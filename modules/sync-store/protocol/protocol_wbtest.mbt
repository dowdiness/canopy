///|
test "wire mutation round-trips between encode_mutation and decode_mutation" {
  let op_id = OperationId::parse("20000000-0000-4000-8000-000000000001")
  let t = ChangeTime::parse(1700000000000.0)
  let save_op : PendingOp = {
    id: op_id,
    base_revision: BaseRevision::zero(),
    content: Save("hello", t),
  }
  let encoded_save = encode_mutation(save_op)
  assert_eq(decode_mutation(encoded_save, deleting=false), Some(save_op))
  assert_eq(decode_mutation(encoded_save, deleting=true), None)
  let del_op : PendingOp = {
    id: op_id,
    base_revision: BaseRevision::parse(2.0),
    content: Delete,
  }
  let encoded_del = encode_mutation(del_op)
  assert_eq(decode_mutation(encoded_del, deleting=true), Some(del_op))
  assert_eq(decode_mutation(encoded_del, deleting=false), None)
}

///|
test "wire receipt, document, and discovery page round-trip" {
  let doc_id = DocumentId::parse("10000000-0000-4000-8000-000000000001")
  let op_id = OperationId::parse("20000000-0000-4000-8000-000000000001")
  let rev2 = SavedRevision::parse(2.0)
  let rev3 = SavedRevision::parse(3.0)
  let t = ChangeTime::parse(100.0)
  let pending : PendingOp = {
    id: op_id,
    base_revision: BaseRevision::parse(1.0),
    content: Save("hi", t),
  }
  let receipt_body = encode_receipt({
    id: doc_id,
    operation_id: op_id,
    revision: rev2,
  }).stringify()
  assert_eq(decode_receipt(receipt_body, doc_id, pending), Some(rev2))

  let present = RemoteDocument::Present(rev2, "body", t)
  let doc_body = encode_remote_document(doc_id, present).unwrap().stringify()
  assert_eq(decode_remote_document(doc_body, doc_id), Some(present))

  let deleted = RemoteDocument::Deleted(rev3)
  let del_doc_body = encode_remote_document(doc_id, deleted)
    .unwrap()
    .stringify()
  assert_eq(decode_remote_document(del_doc_body, doc_id), Some(deleted))
  assert_eq(encode_remote_document(doc_id, Missing), None)

  let page : DiscoveryPage = {
    documents: [RemoteEntry::Present(doc_id, rev2, "preview", t)],
    next: None,
  }
  assert_eq(
    decode_discovery_page(encode_discovery_page(page).stringify(), None),
    Some(page),
  )
  assert_eq(
    decode_error_code(encode_error_code("account_changed").stringify()),
    Some("account_changed"),
  )
}

///|
test "discovery enforces MAX_PREVIEW_CHARS and BaseRevision enforces upper bound" {
  let id = DocumentId::parse("10000000-0000-4000-8000-000000000001")
  let rev = SavedRevision::parse(1.0)
  let t = ChangeTime::parse(1000.0)
  let ok_preview = "a".repeat(MAX_PREVIEW_CHARS)
  let bad_preview = "a".repeat(MAX_PREVIEW_CHARS + 1)
  let ok_page : DiscoveryPage = {
    documents: [Present(id, rev, ok_preview, t)],
    next: None,
  }
  let bad_page : DiscoveryPage = {
    documents: [Present(id, rev, bad_preview, t)],
    next: None,
  }
  assert_eq(
    decode_discovery_page(encode_discovery_page(ok_page).stringify(), None),
    Some(ok_page),
  )
  assert_eq(
    decode_discovery_page(encode_discovery_page(bad_page).stringify(), None),
    None,
  )
  let max_saved = SavedRevision::parse(9007199254740991.0)
  assert_eq(BaseRevision::from_saved(max_saved), None)
  let max_base_saved = SavedRevision::parse(9007199254740990.0)
  assert_eq(
    BaseRevision::from_saved(max_base_saved).map(r => r.value()),
    Some(9007199254740990.0),
  )
}
