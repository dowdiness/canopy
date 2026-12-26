///|
test "an operation keeps its meaning on the way to the server" {
  let op_id = OperationId::parse("20000000-0000-4000-8000-000000000001")
  let t = ChangeTime::parse(1700000000000.0)
  let save_op : Operation = {
    id: op_id,
    change: Create("hello", t, path=None),
  }
  let encoded_save = encode_operation(save_op)
  assert_eq(decode_operation(encoded_save, deleting=false), Some(save_op))
  assert_eq(decode_operation(encoded_save, deleting=true), None)
  let del_op : Operation = {
    id: op_id,
    change: Delete(BaseRevision::parse(2.0)),
  }
  let encoded_del = encode_operation(del_op)
  assert_eq(decode_operation(encoded_del, deleting=true), Some(del_op))
  assert_eq(decode_operation(encoded_del, deleting=false), None)
}

///|
test "wire receipt, document, and discovery page round-trip" {
  let doc_id = DocumentId::parse("10000000-0000-4000-8000-000000000001")
  let op_id = OperationId::parse("20000000-0000-4000-8000-000000000001")
  let rev2 = SavedRevision::parse(2.0)
  let rev3 = SavedRevision::parse(3.0)
  let t = ChangeTime::parse(100.0)
  let pending : Operation = {
    id: op_id,
    change: Save(BaseRevision::parse(1.0), "hi", t),
  }
  let receipt_body = encode_receipt({
    id: doc_id,
    operation_id: op_id,
    revision: rev2,
  }).stringify()
  assert_eq(decode_receipt(receipt_body, doc_id, pending), Some(rev2))

  for path in [None, Some(DocumentPath::parse("notes/plan.md"))] {
    let present = RemoteDocument::Present(rev2, "body", t, path~)
    let doc_body = encode_remote_document(doc_id, present).unwrap().stringify()
    assert_eq(decode_remote_document(doc_body, doc_id), Some(present))
  }

  let deleted = RemoteDocument::Deleted(rev3)
  let del_doc_body = encode_remote_document(doc_id, deleted)
    .unwrap()
    .stringify()
  assert_eq(decode_remote_document(del_doc_body, doc_id), Some(deleted))
  assert_eq(encode_remote_document(doc_id, Missing), None)

  let path = Some(DocumentPath::parse("notes/plan.md"))
  let page : DiscoveryPage = {
    documents: [RemoteEntry::Present(doc_id, rev2, "preview", t, path~)],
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
    documents: [Present(id, rev, ok_preview, t, path=None)],
    next: None,
  }
  let bad_page : DiscoveryPage = {
    documents: [Present(id, rev, bad_preview, t, path=None)],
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

///|
test "receipt parser accepts only the matching operation and expected revision" {
  let doc_id = DocumentId::parse("10000000-0000-4000-8000-000000000001")
  let op_id = OperationId::parse("20000000-0000-4000-8000-000000000002")
  let pending : Operation = {
    id: op_id,
    change: Create("exact text", ChangeTime::parse(0.0), path=None),
  }
  let valid = "{\"id\":\"10000000-0000-4000-8000-000000000001\",\"operationId\":\"20000000-0000-4000-8000-000000000002\",\"revision\":1}"
  assert_eq(decode_receipt(valid, doc_id, pending).unwrap().value(), 1.0)
  assert_eq(
    decode_receipt(
      valid.replace_all(old="000000000002", new="000000000003"),
      doc_id,
      pending,
    ),
    None,
  )
  assert_eq(
    decode_receipt(
      valid.replace_all(old="\"revision\":1", new="\"revision\":2"),
      doc_id,
      pending,
    ),
    None,
  )
}

///|
test "remote parser distinguishes present documents, tombstones, and malformed tombstones" {
  let doc_id = DocumentId::parse("10000000-0000-4000-8000-000000000001")
  assert_true(
    decode_remote_document(
      "{\"id\":\"10000000-0000-4000-8000-000000000001\",\"revision\":3,\"deleted\":false,\"text\":\"remote\",\"changedAt\":5,\"path\":null}",
      doc_id,
    )
    is Some(RemoteDocument::Present(revision, "remote", _, ..)) &&
    revision.value() == 3.0,
  )
  assert_true(
    decode_remote_document(
      "{\"id\":\"10000000-0000-4000-8000-000000000001\",\"revision\":4,\"deleted\":true,\"text\":null}",
      doc_id,
    )
    is Some(RemoteDocument::Deleted(revision)) &&
    revision.value() == 4.0,
  )
  assert_eq(
    decode_remote_document(
      "{\"id\":\"10000000-0000-4000-8000-000000000001\",\"revision\":4,\"deleted\":true,\"text\":\"invalid\"}",
      doc_id,
    ),
    None,
  )
}

///|
test "discovery parser rejects duplicate IDs and mismatched cursors" {
  let first = "10000000-0000-4000-8000-000000000001"
  let second = "10000000-0000-4000-8000-000000000002"
  let body = "{\"documents\":[{\"id\":\"\{first}\",\"revision\":1,\"deleted\":false,\"preview\":\"First\",\"changedAt\":1,\"path\":null},{\"id\":\"\{second}\",\"revision\":2,\"deleted\":true}],\"next\":\"\{second}\"}"
  guard decode_discovery_page(body, None) is Some(page) else {
    fail("valid discovery page")
  }
  assert_eq(page.documents.length(), 2)
  assert_eq(page.next, Some(second))
  assert_true(
    decode_discovery_page(body.replace(old=second, new=first), None) is None,
  )
  assert_true(
    decode_discovery_page(
      body.replace(old="\"next\":\"\{second}\"", new="\"next\":\"other\""),
      None,
    )
    is None,
  )
}

///|
test "error parser rejects ambiguous response shapes" {
  assert_eq(
    decode_error_code("{\"error\":\"revision_conflict\"}"),
    Some("revision_conflict"),
  )
  assert_eq(
    decode_error_code("{\"error\":\"revision_conflict\",\"extra\":true}"),
    None,
  )
}

///|
test "a document or operation ID is a whole UUID of a known version and variant" {
  for
    value in [
      "a2000000-0000-4000-8000-000000000001", "A2000000-0000-4000-B000-000000000001",
    ] {
    assert_eq(DocumentId::parse(value).value(), value.to_lower())
    assert_eq(OperationId::parse(value).value(), value.to_lower())
  }
  for
    value in [
      "a2000000-0000-9000-8000-000000000001", "a2000000-0000-4000-7000-000000000001",
      "a2000000-0000-4000-8000-000000000001/x", "00000000-0000-0000-0000-000000000000",
      "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF",
    ] {
    let document_id = Some(DocumentId::parse(value)) catch { _ => None }
    assert_eq(document_id, None)
    let operation_id = Some(OperationId::parse(value)) catch { _ => None }
    assert_eq(operation_id, None)
  }
}

///|
test "revisions are whole numbers that JavaScript represents exactly" {
  let base = value => {
    (Some(BaseRevision::parse(value)) catch { _ => None }) is Some(_)
  }
  let saved = value => {
    (Some(SavedRevision::parse(value)) catch { _ => None }) is Some(_)
  }
  assert_true(base(0.0))
  assert_true(base(9007199254740990.0))
  assert_false(base(9007199254740991.0))
  assert_false(base(-1.0))
  assert_false(base(1.5))
  assert_false(saved(0.0))
  assert_true(saved(9007199254740991.0))
  assert_false(saved(9007199254740992.0))
}

///|
test "a mutation has exactly the fields its kind needs" {
  let id = "a2000000-0000-4000-8000-000000000001"
  let empty_save : Json = {
    "operationId": Json(id),
    "baseRevision": 0,
    "text": "",
    "changedAt": 1700000000000,
  }
  assert_true(
    decode_operation(empty_save, deleting=false)
    is Some({ change: Create("", _, path=None), .. }),
  )
  let without_time : Json = {
    "operationId": Json(id),
    "baseRevision": 0,
    "text": "text",
  }
  assert_true(decode_operation(without_time, deleting=false) is None)
  let forged : Json = {
    "operationId": Json(id),
    "baseRevision": 0,
    "owner": "forged",
  }
  assert_true(decode_operation(forged, deleting=false) is None)
  assert_true(decode_operation(forged, deleting=true) is None)
}

///|
test "a save needs a Change time in whole milliseconds since the epoch" {
  let changed_at = (value : Json) => {
    decode_operation(
      {
        "operationId": "a2000000-0000-4000-8000-000000000001",
        "baseRevision": 0,
        "text": "text",
        "changedAt": value,
      },
      deleting=false,
    )
    is Some(_)
  }
  assert_true(changed_at(0))
  assert_false(changed_at(-1))
  assert_false(changed_at(1.5))
  assert_false(changed_at("1"))
}

///|
fn path_of(value : String) -> DocumentPath? {
  Some(DocumentPath::parse(value)) catch {
    _ => None
  }
}

///|
test "a document path stays inside the folder and names a Markdown file" {
  let longest_name = "\{"界".repeat(84)}.md" // 252 + 3 bytes
  let folders = "\{"a".repeat(254)}/".repeat(4) // 1020 bytes
  for
    path in [
      "plan.md",
      "notes/2026/plan.md",
      "日本語/メモ 1.md",
      "a..b.md",
      longest_name,
      "\{folders}a.md",
    ] {
    assert_eq(path_of(path).map(path => path.value()), Some(path))
  }
  for
    path in [
      "",
      ".md",
      "../x.md",
      "a/../x.md",
      "/x.md",
      "a//x.md",
      "x.md/",
      "./x.md",
      ".x.md",
      ".git/x.md",
      "a\\x.md",
      "a\nx.md",
      "a\u{0}x.md",
      "a\u{85}x.md",
      "x.txt",
      "x.MD",
      "notes",
      "a\{longest_name}",
      "a\{longest_name}/x.md",
      "\{folders}ab.md",
    ] {
    assert_eq(path_of(path), None)
  }
}

///|
test "only the case of ASCII letters is ignored between paths" {
  assert_true(path_of("Notes/Plan.md") == path_of("notes/pLAN.md"))
  assert_true(path_of("É.md") != path_of("é.md"))
  assert_true(path_of("a.md") != path_of("b.md"))
}

///|
test "a change sends only what changed" {
  let id = OperationId::parse("20000000-0000-4000-8000-000000000001")
  let time = ChangeTime::parse(5.0)
  let path = DocumentPath::parse("notes/plan.md")
  let create : Operation = {
    id,
    change: Create("hello", time, path=Some(path)),
  }
  let rename : Operation = { id, change: Move(BaseRevision::parse(2.0), path), }
  let save : Operation = {
    id,
    change: Save(BaseRevision::parse(2.0), "hello", time),
  }
  assert_eq(
    encode_operation(create).stringify(),
    (
      #|{"operationId":"20000000-0000-4000-8000-000000000001","baseRevision":0,"text":"hello","changedAt":5,"path":"notes/plan.md"}
    ),
  )
  assert_eq(
    encode_operation(rename).stringify(),
    (
      #|{"operationId":"20000000-0000-4000-8000-000000000001","baseRevision":2,"path":"notes/plan.md"}
    ),
  )
  for operation in [create, rename, save] {
    let encoded = encode_operation(operation)
    assert_eq(decode_operation(encoded, deleting=false), Some(operation))
    assert_eq(decode_operation(encoded, deleting=true), None)
  }
  // Text and path go together only for a new document.
  let both : Json = {
    "operationId": Json(id.value()),
    "baseRevision": 1,
    "text": "hello",
    "changedAt": 5,
    "path": "notes/plan.md",
  }
  assert_eq(decode_operation(both, deleting=false), None)
}

///|
test "a path a server sent is checked like any other" {
  let id = DocumentId::parse("10000000-0000-4000-8000-000000000001")
  let document = path => {
    "{\"id\":\"\{id}\",\"revision\":1,\"deleted\":false,\"text\":\"t\",\"changedAt\":1,\"path\":\{path}}"
  }
  let page = path => {
    "{\"documents\":[{\"id\":\"\{id}\",\"revision\":1,\"deleted\":false,\"preview\":\"p\",\"changedAt\":1,\"path\":\{path}}],\"next\":null}"
  }
  for path in ["null", "\"a/b.md\""] {
    assert_true(decode_remote_document(document(path), id) is Some(_))
    assert_true(decode_discovery_page(page(path), None) is Some(_))
  }
  for path in ["\"../b.md\"", "\"/b.md\"", "1"] {
    assert_eq(decode_remote_document(document(path), id), None)
    assert_eq(decode_discovery_page(page(path), None), None)
  }
}

///|
test "the JSON of a stored operation" {
  let id = OperationId::parse("20000000-0000-4000-8000-000000000001")
  let time = ChangeTime::parse(5.0)
  let base = BaseRevision::parse(3.0)
  let changes : Array[Change] = [
    Create("t", time, path=None),
    Save(base, "t", time),
    Delete(base),
  ]
  let json = changes.map(change => {
    let operation : Operation = { id, change, }
    let json = @json.ToJson::to_json(operation)
    assert_eq((@json.from_json(json) : Operation), operation)
    json.stringify()
  })
  inspect(
    json.join("\n"),
    content=(
      #|{"id":"20000000-0000-4000-8000-000000000001","change":["Create","t",5,{}]}
      #|{"id":"20000000-0000-4000-8000-000000000001","change":["Save",3,"t",5]}
      #|{"id":"20000000-0000-4000-8000-000000000001","change":["Delete",3]}
    ),
  )
}
