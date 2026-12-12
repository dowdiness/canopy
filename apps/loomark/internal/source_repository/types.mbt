///|
/// The authoritative persisted document: identity plus exact text.
#derive(Eq, Hash, Debug)
pub struct DocumentId(String)

///|
pub impl Compare for DocumentId with fn compare(self, other) {
  // Three hex digits separate most random UUIDs before a full equality check.
  for i in 0..<3 {
    let a = self.0[i]
    let b = other.0[i]
    if a != b {
      return a.compare(b)
    }
  }
  // UUIDs have equal length, so String's shortlex order is lexical here.
  if self == other {
    0
  } else {
    self.0.compare(other.0)
  }
}

///|
fn valid_uuid(value : String) -> Bool {
  guard value.length() == 36 else { return false }
  for i in 0..<36 {
    if i == 8 || i == 13 || i == 18 || i == 23 {
      guard value[i] == '-' else { return false }
    } else {
      guard value[i] is ('0'..<='9' | 'a'..<='f' | 'A'..<='F') else {
        return false
      }
    }
  }
  value[14] is ('1'..<='8') && value[19] is ('8' | '9' | 'a' | 'b' | 'A' | 'B')
}

///|
pub fn DocumentId::parse(value : String) -> DocumentId raise DocumentError {
  guard valid_uuid(value) else { raise InvalidIdentity }
  DocumentId(value)
}

///|
pub fn DocumentId::value(self : Self) -> String {
  self.0
}

///|
/// When a document's text last changed, in whole milliseconds since the epoch
/// by the clock of the device where it changed. It travels with the text, so
/// every device orders documents the same way.
#derive(Eq, Compare, Debug)
pub struct ChangeTime(Double)

///|
/// The device clock, read by the shell at the moment text changes.
pub fn ChangeTime::now() -> ChangeTime {
  ChangeTime(@browser.now())
}

///|
#derive(Eq, Debug)
pub(all) suberror InvalidChangeTime

///|
/// The rule every boundary shares: whole milliseconds from the epoch up to
/// the largest integer JavaScript represents exactly.
pub fn ChangeTime::parse(value : Double) -> ChangeTime raise InvalidChangeTime {
  guard value >= 0.0 &&
    value <= 9007199254740991.0 &&
    @double.floor(value) == value else {
    raise InvalidChangeTime
  }
  ChangeTime(value)
}

///|
pub fn ChangeTime::value(self : Self) -> Double {
  self.0
}

///|
/// A document's position in the Document index: its Change time, then its
/// Document ID for documents changed at the same time.
#derive(Eq, Debug)
pub(all) struct IndexKey(ChangeTime, DocumentId)

///|
/// Document index order: the most recently changed document first, and
/// Document ID order among documents changed at the same time.
pub impl Compare for IndexKey with fn compare(self, other) {
  match other.0.compare(self.0) {
    0 => self.1.compare(other.1)
    order => order
  }
}

///|
/// The item that leads the Document index among `items`.
pub fn[T] first_in_index(items : Iter[T], index_key : (T) -> IndexKey) -> T? {
  items.fold(init=None, (first, item) => {
    match first {
      Some(first) if index_key(first) <= index_key(item) => Some(first)
      _ => Some(item)
    }
  })
}

///|
/// One version of a document's content: its text and the Change time of that
/// text. Saved documents, remote revisions, and pending saves each hold one.
#derive(Eq, Debug)
pub(all) struct Content(String, ChangeTime)

///|
pub fn Content::text(self : Self) -> String {
  self.0
}

///|
pub fn Content::changed_at(self : Self) -> ChangeTime {
  self.1
}

///|
#derive(Eq, Debug)
pub struct Document(DocumentId, Content)

///|
/// An advisory startup-selection hint parsed from accepted SavedDocuments.
#derive(Eq, Debug)
pub struct EditingDocumentHint(DocumentId)

///|
#derive(Eq, Debug)
pub(all) suberror DocumentError {
  InvalidIdentity
}

///|
pub fn Document::create(
  id : DocumentId,
  text : String,
  changed_at : ChangeTime,
) -> Document {
  Document(id, Content(text, changed_at))
}

///|
pub fn Document::update(
  self : Self,
  text : String,
  changed_at : ChangeTime,
) -> Document {
  Document(self.0, Content(text, changed_at))
}

///|
pub fn Document::with_content(self : Self, content : Content) -> Document {
  Document(self.0, content)
}

///|
/// The working copy holding `text`. Text equal to one of the `known`
/// versions keeps that version, Change time included (the first match wins);
/// other text takes `changed_at`.
pub fn Document::working(
  self : Self,
  text : String,
  changed_at : ChangeTime,
  known~ : Array[Content],
) -> Document {
  match known.search_by(content => content.text() == text) {
    Some(index) => Document(self.0, known[index])
    None => self.update(text, changed_at)
  }
}

///|
pub fn Document::id(self : Self) -> DocumentId {
  self.0
}

///|
pub fn Document::content(self : Self) -> Content {
  self.1
}

///|
pub fn Document::text(self : Self) -> String {
  self.1.text()
}

///|
pub fn Document::changed_at(self : Self) -> ChangeTime {
  self.1.changed_at()
}

///|
/// The position of this document in the Document index.
pub fn Document::index_key(self : Self) -> IndexKey {
  IndexKey(self.changed_at(), self.0)
}

///|
#derive(Eq, Debug)
pub(all) enum RepositoryIssue {
  InvalidSource(String)
  UnsupportedSourceSchema(String)
  InvalidDocumentReplica(String)
  UnknownRecord(String)
  UnsupportedRecord(String)
  UnsupportedKey(Int32)
}

///|
#derive(Eq, Debug)
pub(all) suberror ReplicaApplyError {
  StaleReplica
  StorageKeyConflict
  InvalidReplicaWrite
}

///|
#derive(Eq, Debug)
pub(all) enum RepositoryChange {
  Stored(Document)
  Deleted(DocumentId)
}

///|
#derive(Eq, Debug)
pub struct SavedDocuments {
  priv documents : @sorted_map.SortedMap[DocumentId, Document]
  priv issues_value : Array[RepositoryIssue]
  priv accounts : @sorted_map.SortedMap[
    AccountId,
    @sorted_map.SortedMap[DocumentId, DocumentReplica],
  ]
}

///|
/// Only unreadable records can occupy a key absent from the decoded snapshot.
fn SavedDocuments::blocked(self : Self, key : String) -> Bool {
  self.issues_value
  .iter()
  .any(issue => {
    match issue {
      InvalidSource(k) | InvalidDocumentReplica(k) => k == key
      _ => false
    }
  })
}

///|
pub fn SavedDocuments::from_documents(
  documents : Array[Document],
) -> SavedDocuments? {
  let by_id = @sorted_map.SortedMap::from_iter(
    documents.iter().map(d => (d.id(), d)),
  )
  guard by_id.length() == documents.length() else { return None }
  Some({
    documents: by_id,
    issues_value: [],
    accounts: @sorted_map.SortedMap::empty(),
  })
}

///|
/// Traverse this snapshot in lexical Document ID order.
pub fn SavedDocuments::all(self : Self) -> Iter[Document] {
  self.documents.values()
}

///|
pub fn SavedDocuments::find(self : Self, id : DocumentId) -> Document? {
  self.documents.get(id)
}

///|
pub fn SavedDocuments::editing_document_hint(
  self : Self,
  document_id : DocumentId,
) -> EditingDocumentHint? {
  self.find(document_id).map(document => EditingDocumentHint(document.id()))
}

///|
pub fn SavedDocuments::issues(self : Self) -> ArrayView[RepositoryIssue] {
  self.issues_value.exact_view()
}

///|
pub fn SavedDocuments::replicas_for(
  self : Self,
  account : AccountId,
) -> @sorted_map.SortedMap[DocumentId, DocumentReplica] {
  self.accounts.get(account).unwrap_or(@sorted_map.SortedMap::empty())
}

///|
pub fn SavedDocuments::replicas(self : Self) -> Iter[DocumentReplica] {
  self.accounts.values().flat_map(group => group.values())
}

///|
pub fn SavedDocuments::replica(
  self : Self,
  account : AccountId,
  document_id : DocumentId,
) -> DocumentReplica? {
  self.accounts.get(account).bind(group => group.get(document_id))
}

///|
pub fn SavedDocuments::apply_replica(
  self : Self,
  replica : DocumentReplica,
) -> SavedDocuments raise ReplicaApplyError {
  let (account, id) = replica.identity()
  let group = self.replicas_for(account)
  match group.get(id) {
    Some(previous) => {
      guard replica.generation > previous.generation else { raise StaleReplica }
    }
    None if self.blocked(replica_key(account, id)) => raise StorageKeyConflict
    None => ()
  }
  {
    ..self,
    accounts: self.accounts.insert(account, group.insert(id, replica)),
  }
}

///|
/// Apply the complete semantic result of one committed IndexedDB transaction.
/// Compound replica writes must become visible in memory as one change too.
pub fn SavedDocuments::apply_replica_write(
  self : Self,
  write : ReplicaWrite,
) -> SavedDocuments raise ReplicaApplyError {
  match write {
    Store(replica) => self.apply_replica(replica)
    Remove(replica) => {
      let (account, id) = replica.identity()
      guard self.accounts.get(account) is Some(group) && group.contains(id) else {
        raise InvalidReplicaWrite
      }
      let accounts = if group.length() == 1 {
        self.accounts.remove(account)
      } else {
        self.accounts.insert(account, group.remove(id))
      }
      { ..self, accounts, }
    }
    Fork(replica, recovery) => {
      guard self.find(recovery.id()) is None &&
        self.apply(Stored(recovery)) is Some(with_recovery) else {
        raise InvalidReplicaWrite
      }
      with_recovery.apply_replica(replica)
    }
    PromoteSource(replica) => {
      let (account, id) = replica.identity()
      guard replica.document() is Some(document) &&
        self.find(id) == Some(document) &&
        self.replica(account, id) is None &&
        self.apply(Deleted(id)) is Some(without_source) else {
        raise InvalidReplicaWrite
      }
      without_source.apply_replica(replica)
    }
  }
}

///|
fn SavedDocuments::can_store(self : Self, id : DocumentId) -> Bool {
  self.issues_value.is_empty() ||
  self.documents.contains(id) ||
  !self.blocked(source_key(id))
}

///|
pub fn SavedDocuments::apply(
  self : Self,
  change : RepositoryChange,
) -> SavedDocuments? {
  match change {
    Stored(document) => {
      guard self.can_store(document.id()) else { return None }
      Some({
        ..self,
        documents: self.documents.insert(document.id(), document),
      })
    }
    Deleted(id) => {
      let documents = self.documents.remove(id)
      guard documents.length() != self.documents.length() else { return None }
      Some({ ..self, documents, })
    }
  }
}

///|
pub extend Document with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend Document with Eq::{equal, not_equal}

///|
pub extend DocumentError with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend DocumentError with Eq::{equal, not_equal}

///|
pub extend DocumentId with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend DocumentId with Eq::{equal, not_equal}

///|
pub extend DocumentId with Compare::{compare, op_lt, op_le, op_gt, op_ge}

///|
pub extend DocumentId with Hash::{hash, hash_combine}

///|
pub extend EditingDocumentHint with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend EditingDocumentHint with Eq::{equal, not_equal}

///|
pub extend ReplicaApplyError with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend ReplicaApplyError with Eq::{equal, not_equal}

///|
pub extend RepositoryChange with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend RepositoryChange with Eq::{equal, not_equal}

///|
pub extend RepositoryIssue with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend RepositoryIssue with Eq::{equal, not_equal}

///|
pub extend SavedDocuments with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend SavedDocuments with Eq::{equal, not_equal}

///|
pub extend ChangeTime with Eq::{equal, not_equal}

///|
pub extend ChangeTime with Compare::{compare, op_lt, op_le, op_gt, op_ge}

///|
pub extend ChangeTime with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend Content with Eq::{equal, not_equal}

///|
pub extend Content with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend InvalidChangeTime with Eq::{equal, not_equal}

///|
pub extend InvalidChangeTime with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend IndexKey with Eq::{equal, not_equal}

///|
pub extend IndexKey with Compare::{compare, op_lt, op_le, op_gt, op_ge}

///|
pub extend IndexKey with @moonbitlang/core/debug.Debug::{to_repr}
