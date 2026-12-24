///|
/// D1 returned something this server never writes.
pub(all) suberror UnreadableRow {
  UnreadableRow
}

///|
fn read_document(row : Json) -> @protocol.RemoteDocument raise {
  match row {
    {
      "deleted": 0,
      "revision": Number(revision, ..),
      "text": String(text),
      "changed_at": Number(changed_at, ..),
      ..
    } =>
      Present(
        @protocol.SavedRevision::parse(revision),
        text,
        @protocol.ChangeTime::parse(changed_at),
      )
    {
      "deleted": 1,
      "revision": Number(revision, ..),
      "text": Null,
      "changed_at": Null,
      ..
    } => Deleted(@protocol.SavedRevision::parse(revision))
    _ => raise UnreadableRow
  }
}

///|
fn read_entry(row : Json) -> @protocol.RemoteEntry raise {
  match row {
    {
      "deleted": 0,
      "id": String(id),
      "revision": Number(revision, ..),
      "preview": String(preview),
      "changed_at": Number(changed_at, ..),
      ..
    } if preview.char_length() <= @protocol.MAX_PREVIEW_CHARS =>
      Present(
        @protocol.DocumentId::parse(id),
        @protocol.SavedRevision::parse(revision),
        preview,
        @protocol.ChangeTime::parse(changed_at),
      )
    {
      "deleted": 1,
      "id": String(id),
      "revision": Number(revision, ..),
      "preview": Null,
      "changed_at": Null,
      ..
    } =>
      Deleted(
        @protocol.DocumentId::parse(id),
        @protocol.SavedRevision::parse(revision),
      )
    _ => raise UnreadableRow
  }
}
