///|
fn rdoc(id : String, text : String) -> Document {
  Document::create(test_document_id(id), text, ChangeTime(0.0))
}

///|
fn rentry(id : String, text : String) -> @indexed_db.Entry {
  let document = rdoc(id, text)
  @indexed_db.Entry::StringRecord(
    source_key(document.id()),
    encode_document(document),
  )
}

///|
test "reconciliation orders documents and preserves unrelated observations" {
  let (saved, selected) = reconcile_scan([
    rentry("b", "# B\n"),
    rentry("a", "# A\n"),
    @indexed_db.Entry::StringRecord("other", "x"),
  ])
  guard selected is Some(selected) else { fail("missing selection") }
  assert_eq(selected.id(), test_document_id("a"))
  assert_eq(saved.all().map(Document::id).to_array(), [
    test_document_id("a"),
    test_document_id("b"),
  ])
  assert_eq(saved.issues(), [RepositoryIssue::UnknownRecord("other")])
}

///|
test "reconciliation isolates malformed unknown and unsupported records" {
  let (saved, selected) = reconcile_scan([
    @indexed_db.Entry::StringRecord("source/v1/bad", "nope"),
    @indexed_db.Entry::UnsupportedValue("source/v1/binary"),
    @indexed_db.Entry::StringRecord("source/v2/future", "x"),
    @indexed_db.Entry::UnsupportedValue("metadata"),
    @indexed_db.Entry::UnsupportedKey(4),
  ])
  assert_eq(selected, None)
  assert_eq(saved.all().count(), 0)
  assert_eq(saved.issues(), [
    RepositoryIssue::InvalidSource("source/v1/bad"),
    RepositoryIssue::InvalidSource("source/v1/binary"),
    RepositoryIssue::UnsupportedSourceSchema("source/v2/future"),
    RepositoryIssue::UnsupportedRecord("metadata"),
    RepositoryIssue::UnsupportedKey(4),
  ])
}

///|
test "only exact editing-document string selects a valid document" {
  let entries = [
    rentry("a", "a"),
    rentry("b", "b"),
    @indexed_db.Entry::StringRecord(
      "editing-document",
      test_document_id("b").value(),
    ),
  ]
  let (_, selected) = reconcile_scan(entries)
  guard selected is Some(selected) else { fail("missing selection") }
  assert_eq(selected.id(), test_document_id("b"))
  let (_, fallback) = reconcile_scan([
    rentry("a", "a"),
    @indexed_db.Entry::StringRecord("editing-document", "missing"),
  ])
  guard fallback is Some(fallback) else { fail("missing fallback") }
  assert_eq(fallback.id(), test_document_id("a"))
  let (_, non_string_fallback) = reconcile_scan([
    rentry("a", "a"),
    @indexed_db.Entry::UnsupportedValue("editing-document"),
  ])
  guard non_string_fallback is Some(non_string_fallback) else {
    fail("missing non-string fallback")
  }
  assert_eq(non_string_fallback.id(), test_document_id("a"))
}

///|
test "duplicate valid payload ids are not admitted twice" {
  let (saved, _) = reconcile_scan([
    rentry("a", "a"),
    @indexed_db.Entry::StringRecord(
      source_key(test_document_id("b")),
      encode_document(rdoc("a", "other")),
    ),
  ])
  assert_eq(saved.all().map(Document::id).to_array(), [test_document_id("a")])
  assert_eq(saved.issues(), [
    RepositoryIssue::InvalidSource(source_key(test_document_id("b"))),
  ])
}

///|
test "a repeated source key keeps its first valid document" {
  let (saved, _) = reconcile_scan([rentry("a", "first"), rentry("a", "second")])
  assert_eq(saved.all().to_array(), [rdoc("a", "first")])
  assert_eq(saved.issues(), [InvalidSource(source_key(test_document_id("a")))])
}

///|
test "replica scans and insertions use lexical account order then document ID" {
  let aa = test_account(value="aa")
  let z = test_account(value="z")
  let first = DocumentReplica(aa, rdoc("a", "first"))
  let middle = DocumentReplica(aa, rdoc("b", "middle"))
  let last = DocumentReplica(z, rdoc("a", "last"))
  fn entry(replica : DocumentReplica) -> @indexed_db.Entry {
    @indexed_db.Entry::StringRecord(
      replica_key(replica.account(), replica.document_id()),
      encode_replica(replica),
    )
  }
  let (saved, _) = reconcile_scan([
    entry(last),
    entry(first),
    entry(DocumentReplica(aa, rdoc("a", "duplicate"))),
  ])
  assert_eq(saved.issues(), [
    InvalidDocumentReplica(replica_key(aa, first.document_id())),
  ])
  let next = saved.apply_replica(middle)
  assert_eq(saved.replicas().to_array(), [first, last])
  assert_eq(next.replicas().to_array(), [first, middle, last])
  assert_eq(next.replica(aa, first.document_id()), Some(first))
  assert_eq(next.replica(z, first.document_id()), Some(last))
  assert_eq(next.replica(z, middle.document_id()), None)
}

///|
test "opening empty scan is ready without writing" {
  let (saved, selected) = reconcile_scan([])
  assert_eq(saved.all().count(), 0)
  assert_eq(selected, None)
}

///|
test "legacy sources remain readable beside account-scoped replicas" {
  let account_a = DocumentReplica(test_account(), rdoc("shared", "A"))
  let account_b = DocumentReplica(
    test_account(value="account-b"),
    rdoc("shared", "B"),
  )
  let (saved, selected) = reconcile_scan([
    rentry("legacy", "legacy text"),
    @indexed_db.Entry::StringRecord(
      replica_key(test_account(value="account-b"), test_document_id("shared")),
      encode_replica(account_b),
    ),
    @indexed_db.Entry::StringRecord(
      replica_key(test_account(), test_document_id("shared")),
      encode_replica(account_a),
    ),
  ])
  assert_eq(selected, Some(rdoc("legacy", "legacy text")))
  assert_eq(saved.all().to_array(), [rdoc("legacy", "legacy text")])
  assert_eq(saved.replicas_for(test_account()).values().to_array(), [account_a])
  assert_eq(
    saved.replicas_for(test_account(value="account-b")).values().to_array(),
    [account_b],
  )
  assert_true(saved.replicas_for(test_account(value="account-c")).is_empty())
  assert_eq(saved.issues(), [])
}

///|
test "malformed sync data is isolated without hiding legacy sources" {
  let key = replica_key(test_account(), test_document_id("bad"))
  let (saved, selected) = reconcile_scan([
    rentry("legacy", "safe"),
    @indexed_db.Entry::StringRecord(key, "{}"),
    @indexed_db.Entry::StringRecord("replica/malformed", "malformed"),
  ])
  assert_eq(selected, Some(rdoc("legacy", "safe")))
  assert_true(saved.replicas_for(test_account()).is_empty())
  assert_eq(saved.issues(), [
    RepositoryIssue::InvalidDocumentReplica(key),
    RepositoryIssue::InvalidDocumentReplica("replica/malformed"),
  ])
}

///|
test "index order puts the latest Change time first and breaks ties by Document ID" {
  let first = IndexKey(ChangeTime(5.0), test_document_id("a"))
  let tied = IndexKey(ChangeTime(5.0), test_document_id("b"))
  let older = IndexKey(ChangeTime(4.0), test_document_id("0"))
  let keys = [older, tied, first]
  keys.sort()
  assert_true(keys == [first, tied, older])
}

///|
test "without an editing hint startup selects the most recently changed Source" {
  fn entry(id : String, time : Double) -> @indexed_db.Entry {
    let document = Document::create(test_document_id(id), id, ChangeTime(time))
    @indexed_db.Entry::StringRecord(
      source_key(document.id()),
      encode_document(document),
    )
  }

  let (_, selected) = reconcile_scan([
    entry("a", 1.0),
    entry("c", 3.0),
    entry("b", 2.0),
  ])
  assert_eq(
    selected.map(document => document.id()),
    Some(test_document_id("c")),
  )
}
