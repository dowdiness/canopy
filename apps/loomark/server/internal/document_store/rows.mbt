///|
fn read_document(row : Json) -> @protocol.RemoteDocument raise {
  match row {
    {
      "deleted": 0,
      "revision": Number(revision, ..),
      "text": String(text),
      "changed_at": Number(changed_at, ..),
      "path": path,
      ..
    } =>
      Present(
        @protocol.SavedRevision::parse(revision),
        text,
        @protocol.ChangeTime::parse(changed_at),
        path=read_path(path),
      )
    {
      "deleted": 1,
      "revision": Number(revision, ..),
      "text": Null,
      "changed_at": Null,
      ..
    } => Deleted(@protocol.SavedRevision::parse(revision))
    _ => raise @d1.InvalidResult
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
      "path": path,
      ..
    } if preview.char_length() <= @protocol.MAX_PREVIEW_CHARS =>
      Present(
        @protocol.DocumentId::parse(id),
        @protocol.SavedRevision::parse(revision),
        preview,
        @protocol.ChangeTime::parse(changed_at),
        path=read_path(path),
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
    _ => raise @d1.InvalidResult
  }
}

///|
fn read_path(value : Json) -> @protocol.DocumentPath? raise {
  match value {
    Null => None
    String(path) => Some(@protocol.DocumentPath::parse(path))
    _ => raise @d1.InvalidResult
  }
}
