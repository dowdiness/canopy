///|
pub fn encode_error_code(code : String) -> Json {
  { "error": Json(code) }
}

///|
pub fn decode_error_code(body : String) -> String? {
  try {
    guard @json.parse(body) is Object(f) &&
      f.length() == 1 &&
      f is { "error": String(code), .. } else {
      return None
    }
    Some(code)
  } catch {
    _ => None
  }
}

///|
pub fn encode_mutation(op : PendingOp) -> Json {
  let fields : Map[String, Json] = {
    "operationId": Json(op.id.value()),
    "baseRevision": Json(op.base_revision.value()),
  }
  if op.content is (Save(text, changed_at) | Create(text, changed_at, _)) {
    fields["text"] = Json(text)
    fields["changedAt"] = Json(changed_at.value())
  }
  if op.content is (Create(_, _, path) | Move(path)) {
    fields["path"] = Json(path.value())
  }
  Json(fields)
}

///|
pub fn decode_mutation(value : Json, deleting~ : Bool) -> PendingOp? {
  try {
    guard value is Object(f) else { return None }
    match f {
      { "operationId": String(op_id), "baseRevision": Number(base_rev, ..), .. } if deleting &&
        f.length() == 2 =>
        Some({
          id: OperationId::parse(op_id),
          base_revision: BaseRevision::parse(base_rev),
          content: Delete,
        })
      {
        "operationId": String(op_id),
        "baseRevision": Number(base_rev, ..),
        "text": String(text),
        "changedAt": Number(changed_at, ..),
        ..
      } if !deleting && f.length() == 4 =>
        Some({
          id: OperationId::parse(op_id),
          base_revision: BaseRevision::parse(base_rev),
          content: Save(text, ChangeTime::parse(changed_at)),
        })
      {
        "operationId": String(op_id),
        "baseRevision": 0,
        "text": String(text),
        "changedAt": Number(changed_at, ..),
        "path": String(path),
        ..
      } if !deleting && f.length() == 5 =>
        Some({
          id: OperationId::parse(op_id),
          base_revision: BaseRevision::zero(),
          content: Create(
            text,
            ChangeTime::parse(changed_at),
            DocumentPath::parse(path),
          ),
        })
      {
        "operationId": String(op_id),
        "baseRevision": Number(base_rev, ..),
        "path": String(path),
        ..
      } if !deleting && f.length() == 3 =>
        Some({
          id: OperationId::parse(op_id),
          base_revision: BaseRevision::parse(base_rev),
          content: Move(DocumentPath::parse(path)),
        })
      _ => None
    }
  } catch {
    _ => None
  }
}

///|
pub fn encode_receipt(receipt : Receipt) -> Json {
  {
    "id": Json(receipt.id.value()),
    "operationId": Json(receipt.operation_id.value()),
    "revision": Json(receipt.revision.value()),
  }
}

///|
pub fn decode_receipt(
  body : String,
  doc_id : DocumentId,
  pending : PendingOp,
) -> SavedRevision? {
  try {
    guard @json.parse(body) is Object(f) &&
      f.length() == 3 &&
      f
      is {
        "id": String(id),
        "operationId": String(op),
        "revision": Number(rev, ..),
        ..
      } &&
      id == doc_id.value() &&
      op == pending.id.value() else {
      return None
    }
    let revision = SavedRevision::parse(rev)
    if revision.value() == pending.base_revision.value() + 1.0 {
      Some(revision)
    } else {
      None
    }
  } catch {
    _ => None
  }
}

///|
fn encode_path(path : DocumentPath?) -> Json {
  path.map_or(Json::null(), path => Json(path.value()))
}

///|
/// A path, or `null` for a document that has none.
pub fn decode_path(value : Json) -> DocumentPath? raise InvalidValue {
  match value {
    Null => None
    String(path) => Some(DocumentPath::parse(path))
    _ => raise InvalidDocumentPath
  }
}

///|
pub fn encode_remote_document(id : DocumentId, doc : RemoteDocument) -> Json? {
  match doc {
    Missing => None
    Present(revision, text, changed_at, path~) =>
      Some({
        "id": Json(id.value()),
        "revision": Json(revision.value()),
        "deleted": false,
        "text": Json(text),
        "changedAt": Json(changed_at.value()),
        "path": encode_path(path),
      })
    Deleted(revision) =>
      Some({
        "id": Json(id.value()),
        "revision": Json(revision.value()),
        "deleted": true,
        "text": Json::null(),
      })
  }
}

///|
pub fn decode_remote_document(
  body : String,
  doc_id : DocumentId,
) -> RemoteDocument? {
  try {
    guard @json.parse(body) is Object(f) else { return None }
    match f {
      {
        "id": String(id),
        "revision": Number(rev, ..),
        "deleted": False,
        "text": String(text),
        "changedAt": Number(t, ..),
        "path": path,
        ..
      } if f.length() == 6 && id == doc_id.value() =>
        Some(
          Present(
            SavedRevision::parse(rev),
            text,
            ChangeTime::parse(t),
            path=decode_path(path),
          ),
        )
      {
        "id": String(id),
        "revision": Number(rev, ..),
        "deleted": True,
        "text": Null,
        ..
      } if f.length() == 4 && id == doc_id.value() =>
        Some(Deleted(SavedRevision::parse(rev)))
      _ => None
    }
  } catch {
    _ => None
  }
}

///|
pub fn encode_remote_entry(entry : RemoteEntry) -> Json {
  match entry {
    Present(id, revision, preview, changed_at, path~) =>
      {
        "id": Json(id.value()),
        "revision": Json(revision.value()),
        "deleted": false,
        "preview": Json(preview),
        "changedAt": Json(changed_at.value()),
        "path": encode_path(path),
      }
    Deleted(id, revision) =>
      {
        "id": Json(id.value()),
        "revision": Json(revision.value()),
        "deleted": true,
      }
  }
}

///|
pub fn encode_discovery_page(page : DiscoveryPage) -> Json {
  let next = match page.next {
    Some(cursor) => Json(cursor)
    None => Json::null()
  }
  { "documents": Json(page.documents.map(encode_remote_entry)), "next": next }
}

///|
pub fn decode_discovery_page(body : String, after : String?) -> DiscoveryPage? {
  try {
    guard @json.parse(body) is Object(f) &&
      f.length() == 2 &&
      f is { "documents": Array(items), "next": next_json, .. } else {
      return None
    }
    let documents : Array[RemoteEntry] = []
    let mut previous = after
    for item in items {
      guard item is Object(e) else { return None }
      let entry = match e {
        {
          "id": String(id),
          "revision": Number(rev, ..),
          "deleted": False,
          "preview": String(preview),
          "changedAt": Number(t, ..),
          "path": path,
          ..
        } if e.length() == 6 && preview.char_length() <= MAX_PREVIEW_CHARS =>
          RemoteEntry::Present(
            DocumentId::parse(id),
            SavedRevision::parse(rev),
            preview,
            ChangeTime::parse(t),
            path=decode_path(path),
          )
        { "id": String(id), "revision": Number(rev, ..), "deleted": True, .. } if e.length() ==
          3 =>
          RemoteEntry::Deleted(DocumentId::parse(id), SavedRevision::parse(rev))
        _ => return None
      }
      let id = entry.document_id().value()
      guard previous is None || previous.unwrap() < id else { return None }
      previous = Some(id)
      documents.push(entry)
    }
    let next = match next_json {
      Null => None
      String(cursor) => {
        let parsed = DocumentId::parse(cursor)
        guard documents.length() > 0 && previous == Some(parsed.value()) else {
          return None
        }
        Some(parsed.value())
      }
      _ => return None
    }
    Some({ documents, next, })
  } catch {
    _ => None
  }
}
