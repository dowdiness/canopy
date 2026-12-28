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
  operation : Operation,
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
      op == operation.id.value() else {
      return None
    }
    let revision = SavedRevision::parse(rev)
    if revision.value() == operation.change.base_revision().value() + 1.0 {
      Some(revision)
    } else {
      None
    }
  } catch {
    _ => None
  }
}

///|
/// A document without a path says nothing about it.
fn with_path(fields : Map[String, Json], path : DocumentPath?) -> Json {
  if path is Some(path) {
    fields["path"] = Json(path)
  }
  Json(fields)
}

///|
fn path_in(fields : Map[String, Json]) -> DocumentPath? raise {
  fields.get("path").map(path => @json.from_json(path))
}

///|
pub fn encode_remote_document(id : DocumentId, doc : RemoteDocument) -> Json? {
  match doc {
    Missing => None
    Present(revision, text, changed_at, path~) =>
      Some(
        with_path(
          {
            "id": Json(id.value()),
            "revision": Json(revision.value()),
            "deleted": false,
            "text": Json(text),
            "changedAt": Json(changed_at.value()),
          },
          path,
        ),
      )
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
        ..
      } if id == doc_id.value() =>
        Some(
          Present(
            SavedRevision::parse(rev),
            text,
            ChangeTime::parse(t),
            path=path_in(f),
          ),
        )
      {
        "id": String(id),
        "revision": Number(rev, ..),
        "deleted": True,
        "text": Null,
        ..
      } if id == doc_id.value() => Some(Deleted(SavedRevision::parse(rev)))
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
      with_path(
        {
          "id": Json(id.value()),
          "revision": Json(revision.value()),
          "deleted": false,
          "preview": Json(preview),
          "changedAt": Json(changed_at.value()),
        },
        path,
      )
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
          ..
        } if preview.char_length() <= MAX_PREVIEW_CHARS =>
          RemoteEntry::Present(
            DocumentId::parse(id),
            SavedRevision::parse(rev),
            preview,
            ChangeTime::parse(t),
            path=path_in(e),
          )
        { "id": String(id), "revision": Number(rev, ..), "deleted": True, .. } =>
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
