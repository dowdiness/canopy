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
/// A change to a text that a device stores until the server answers. Its JSON is
/// what devices have stored, so the form of a case cannot change.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum PendingContent {
  Save(String, ChangeTime)
  Delete
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct PendingOp {
  id : OperationId
  base_revision : BaseRevision
  content : PendingContent
}

///|
/// What the server is asked to do with a document. Only what changed is sent;
/// the server keeps the rest.
#derive(Eq, Debug)
pub(all) enum Change {
  Create(String, ChangeTime, path~ : DocumentPath?)
  Save(BaseRevision, String, ChangeTime)
  /// The text and its Change time stay.
  Move(BaseRevision, DocumentPath)
  Delete(BaseRevision)
}

///|
pub fn Change::base_revision(self : Self) -> BaseRevision {
  match self {
    Create(_, _, ..) => BaseRevision::zero()
    Save(base, _, _) | Move(base, _) | Delete(base) => base
  }
}

///|
/// A change with the ID under which it is sent, and sent again.
#derive(Eq, Debug)
pub(all) struct Operation {
  id : OperationId
  change : Change
}

///|
pub fn PendingOp::operation(self : Self) -> Operation {
  let change : Change = match self.content {
    Save(text, changed_at) if self.base_revision == BaseRevision::zero() =>
      Create(text, changed_at, path=None)
    Save(text, changed_at) => Save(self.base_revision, text, changed_at)
    Delete => Delete(self.base_revision)
  }
  { id: self.id, change, }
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
