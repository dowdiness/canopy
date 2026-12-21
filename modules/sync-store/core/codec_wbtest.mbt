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
