///|
/// One account's documents. Holding this value is what limits every query to
/// that account.
pub struct AccountDocuments {
  priv db : @d1.Database
  priv owner : @d1.Value
}

///|
pub fn AccountDocuments::AccountDocuments(
  db : @d1.Database,
  account : @protocol.AccountId,
) -> AccountDocuments {
  { db, owner: Text(account.value()), }
}

///|
pub enum ChangeOutcome {
  Accepted(@protocol.SavedRevision)
  RevisionConflict
  OperationIdReused
}

///|
const PAGE_SIZE : Int32 = 100

///|
pub async fn AccountDocuments::page(
  self : AccountDocuments,
  after~ : @protocol.DocumentId?,
) -> @protocol.DiscoveryPage {
  let rows = self.db
    .prepare(
      (
        #|SELECT id, revision, deleted, preview, changed_at, path FROM loomark_document
        #|WHERE owner = ?1 AND id > ?2 ORDER BY id LIMIT ?3
      ),
      [
        self.owner,
        Text(after.map_or("", id => id.value())),
        Number((PAGE_SIZE + 1).to_double()),
      ],
    )
    .all()
  let documents = rows[:rows.length().min(PAGE_SIZE)].map(read_entry)
  let has_more = rows.length() > PAGE_SIZE
  {
    documents,
    next: if has_more {
      documents.last().map(entry => entry.document_id().value())
    } else {
      None
    },
  }
}

///|
pub async fn AccountDocuments::open(
  self : AccountDocuments,
  id : @protocol.DocumentId,
) -> @protocol.RemoteDocument {
  let row = self.db
    .prepare(
      "SELECT revision, text, deleted, changed_at, path FROM loomark_document WHERE owner = ?1 AND id = ?2",
      [self.owner, Text(id.value())],
    )
    .first()
  row.map_or(Missing, read_document)
}

///|
/// Apply a change if it was made against the current revision and no other
/// document has its path. D1, not a pre-read here, decides that. The receipt, the document and the answer are
/// one transaction, so a retry of the same operation gets the same answer.
pub async fn AccountDocuments::commit(
  self : AccountDocuments,
  id : @protocol.DocumentId,
  operation : @protocol.Operation,
) -> ChangeOutcome {
  let request_hash = fingerprint(id, operation)
  let results = self.db.batch([
    self.accept_if_current(id, operation, request_hash~),
    self.write_if_accepted(id, operation, request_hash~),
    self.receipt_for(operation),
  ])
  match results[2][:] {
    [] => RevisionConflict
    [{ "request_hash": String(accepted), "revision": Number(revision, ..), .. }] => {
      let revision = @protocol.SavedRevision::parse(revision)
      if accepted == request_hash {
        Accepted(revision)
      } else {
        OperationIdReused
      }
    }
    _ => raise @d1.InvalidResult
  }
}

///|
/// The place is checked here because a violation of the unique index would fail
/// the whole transaction instead of refusing the change.
fn AccountDocuments::accept_if_current(
  self : AccountDocuments,
  id : @protocol.DocumentId,
  operation : @protocol.Operation,
  request_hash~ : String,
) -> @d1.Statement raise {
  let path = match operation.change {
    Create(_, _, path~) => path
    Move(_, path) => Some(path)
    Save(_, _, _) | Delete(_) => None
  }
  self.db.prepare(
    (
      #|INSERT INTO loomark_receipt (owner, operation_id, document_id, request_hash, revision)
      #|SELECT ?1, ?2, ?3, ?4, ?5 + 1
      #|WHERE CASE WHEN ?6 THEN NOT EXISTS (
      #|  SELECT 1 FROM loomark_document WHERE owner = ?1 AND id = ?3
      #|) ELSE EXISTS (
      #|  SELECT 1 FROM loomark_document
      #|  WHERE owner = ?1 AND id = ?3 AND revision = ?5 AND deleted = 0
      #|) END AND NOT EXISTS (
      #|  SELECT 1 FROM loomark_document WHERE owner = ?1 AND path = ?7 AND id <> ?3
      #|)
      #|ON CONFLICT (owner, operation_id) DO NOTHING
    ),
    [
      self.owner,
      Text(operation.id.value()),
      Text(id.value()),
      Text(request_hash),
      Number(operation.change.base_revision().value()),
      sql_bool(operation.change is Create(_, _, ..)),
      path_value(path),
    ],
  )
}

///|
/// Write a change whose receipt this request holds. A retry finds the document
/// already there, or past the revision, and writes nothing.
fn AccountDocuments::write_if_accepted(
  self : AccountDocuments,
  id : @protocol.DocumentId,
  operation : @protocol.Operation,
  request_hash~ : String,
) -> @d1.Statement raise {
  let common : Array[@d1.Value] = [
    self.owner,
    Text(id.value()),
    Number(operation.change.base_revision().value()),
    Text(operation.id.value()),
    Text(request_hash),
  ]
  match operation.change {
    Create(text, changed_at, path~) =>
      self.db.prepare(
        (
          #|INSERT INTO loomark_document (owner, id, revision, text, preview, changed_at, path, deleted)
          #|SELECT ?1, ?2, ?3 + 1, ?6, ?7, ?8, ?9, 0 FROM loomark_receipt
          #|WHERE owner = ?1 AND operation_id = ?4 AND request_hash = ?5 AND NOT EXISTS (
          #|  SELECT 1 FROM loomark_document WHERE owner = ?1 AND id = ?2
          #|)
        ),
        [..common, ..text_columns(text, changed_at), path_value(path)],
      )
    Save(_, text, changed_at) =>
      self.db.prepare(
        update_if_accepted("text = ?6, preview = ?7, changed_at = ?8"),
        [..common, ..text_columns(text, changed_at)],
      )
    Move(_, path) =>
      self.db.prepare(
        update_if_accepted("path = ?6"),
        [..common, path_value(Some(path))],
      )
    // A deleted document gives its place up.
    Delete(_) =>
      self.db.prepare(
        update_if_accepted(
          "text = NULL, preview = NULL, changed_at = NULL, path = NULL, deleted = 1",
        ),
        common,
      )
  }
}

///|
fn path_value(path : @protocol.DocumentPath?) -> @d1.Value {
  path.map_or(Null, path => Text(path.value()))
}

///|
fn text_columns(
  text : String,
  changed_at : @protocol.ChangeTime,
) -> Array[@d1.Value] {
  [Text(text), Text(@lead.extract(text).primary), Number(changed_at.value())]
}

///|
fn update_if_accepted(columns : String) -> String {
  (
    $|UPDATE loomark_document SET revision = ?3 + 1, \{columns}
    $|WHERE owner = ?1 AND id = ?2 AND revision = ?3 AND deleted = 0 AND EXISTS (
    $|  SELECT 1 FROM loomark_receipt
    $|  WHERE owner = ?1 AND operation_id = ?4 AND request_hash = ?5
    $|)
  )
}

///|
fn AccountDocuments::receipt_for(
  self : AccountDocuments,
  operation : @protocol.Operation,
) -> @d1.Statement raise {
  self.db.prepare(
    "SELECT request_hash, revision FROM loomark_receipt WHERE owner = ?1 AND operation_id = ?2",
    [self.owner, Text(operation.id.value())],
  )
}

///|
/// Identifies the whole request, Change time included. Stored receipts depend
/// on the exact form of each case.
async fn fingerprint(
  id : @protocol.DocumentId,
  operation : @protocol.Operation,
) -> String {
  let request = [
    Json(id.value()),
    Json(operation.change.base_revision().value()),
  ]
  match operation.change {
    Create(text, changed_at, path~) => {
      request.append([Json(text), Json(changed_at.value())])
      if path is Some(path) {
        request.push(Json(path.value()))
      }
    }
    Save(_, text, changed_at) =>
      request.append([Json(text), Json(changed_at.value())])
    Move(_, path) => request.push(Json(path.value()))
    Delete(_) => request.push(Json::null())
  }
  @crypto.sha256(Json(request).stringify())
}

///|
fn sql_bool(value : Bool) -> @d1.Value {
  Number(if value { 1.0 } else { 0.0 })
}
