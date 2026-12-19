///|
const MAX_TEXT_BYTES : Int32 = 1024 * 1024

///|
const MAX_REQUEST_BYTES : Int32 = 6 * MAX_TEXT_BYTES + 1024

///|
fn decode_mutation(value : Json, deleting~ : Bool) -> @store.Mutation? {
  try {
    guard value is Object(f) else { return None }
    match f {
      { "operationId": String(op_id), "baseRevision": Number(base_rev, ..), .. } if deleting &&
        f.length() == 2 => Some(@store.Mutation(op_id, base_rev, None))
      {
        "operationId": String(op_id),
        "baseRevision": Number(base_rev, ..),
        "text": String(text),
        "changedAt": Number(changed_at, ..),
        ..
      } if !deleting && f.length() == 4 =>
        Some(
          @store.Mutation(
            op_id,
            base_rev,
            Some(@store.Content(text, changed_at)),
          ),
        )
      _ => None
    }
  } catch {
    _ => None
  }
}

///|
fn metadata_json(value : @store.Metadata) -> Json {
  match value.summary {
    Some({ preview, changed_at, }) =>
      {
        "id": Json(value.id),
        "revision": Json(value.revision),
        "deleted": false,
        "preview": Json(preview),
        "changedAt": Json(changed_at),
      }
    None =>
      {
        "id": Json(value.id),
        "revision": Json(value.revision),
        "deleted": true,
      }
  }
}

///|
fn document_json(value : @store.Document) -> Json {
  match value.content {
    Some({ text, changed_at, }) =>
      {
        "id": Json(value.id),
        "revision": Json(value.revision),
        "deleted": false,
        "text": Json(text),
        "changedAt": Json(changed_at),
      }
    None =>
      {
        "id": Json(value.id),
        "revision": Json(value.revision),
        "deleted": true,
        "text": Json::null(),
      }
  }
}
