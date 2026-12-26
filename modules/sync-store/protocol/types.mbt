///|
pub const MAX_TEXT_BYTES : Int32 = 1048576

///|
/// JSON can spell one byte of a text or a path with six (`\u0061`).
pub const MAX_REQUEST_BYTES : Int32 = 6298624

///|
pub const MAX_PREVIEW_CHARS : Int32 = 80

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum Baseline {
  Missing
  Present(SavedRevision, String, ChangeTime)
}

///|
pub fn Baseline::revision(self : Self) -> SavedRevision? {
  match self {
    Missing => None
    Present(rev, _, _) => Some(rev)
  }
}

///|
pub fn Baseline::next_base_revision(self : Self) -> BaseRevision? {
  match self {
    Missing => Some(BaseRevision::zero())
    Present(rev, _, _) => BaseRevision::from_saved(rev)
  }
}

///|
pub fn Baseline::text(self : Self) -> String? {
  match self {
    Missing => None
    Present(_, text, _) => Some(text)
  }
}

///|
/// Only what changed is sent; the server keeps the rest. Devices store these
/// values, so the form of an existing case cannot change.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum PendingContent {
  Save(String, ChangeTime)
  Delete
  /// A new document that already has a path.
  Create(String, ChangeTime, DocumentPath)
  /// Only the path. The text and its Change time stay.
  Move(DocumentPath)
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct PendingOp {
  id : OperationId
  base_revision : BaseRevision
  content : PendingContent
}

///|
#derive(Eq, Debug)
pub(all) struct Receipt {
  id : DocumentId
  operation_id : OperationId
  revision : SavedRevision
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum RemoteDocument {
  Missing
  /// A document that no folder has yet has no path.
  Present(SavedRevision, String, ChangeTime, path~ : DocumentPath?)
  Deleted(SavedRevision)
}

///|
#derive(Eq, Debug)
pub(all) enum RemoteEntry {
  Present(DocumentId, SavedRevision, String, ChangeTime, path~ : DocumentPath?)
  Deleted(DocumentId, SavedRevision)
}

///|
pub fn RemoteEntry::document_id(self : Self) -> DocumentId {
  match self {
    Present(id, _, _, _, ..) | Deleted(id, _) => id
  }
}

///|
pub fn RemoteEntry::revision(self : Self) -> SavedRevision {
  match self {
    Present(_, rev, _, _, ..) | Deleted(_, rev) => rev
  }
}

///|
#derive(Eq, Debug)
pub(all) struct DiscoveryPage {
  documents : Array[RemoteEntry]
  next : String?
}
