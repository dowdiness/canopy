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
        #|SELECT id, revision, deleted, preview, changed_at FROM loomark_document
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
      "SELECT revision, text, deleted, changed_at FROM loomark_document WHERE owner = ?1 AND id = ?2",
      [self.owner, Text(id.value())],
    )
    .first()
  row.map_or(Missing, read_document)
}

///|
/// Apply a change if it was made against the current revision. D1, not a
/// pre-read here, decides that. The receipt, the document and the answer are
/// one transaction, so a retry of the same operation gets the same answer.
pub async fn AccountDocuments::commit(
  self : AccountDocuments,
  id : @protocol.DocumentId,
  operation : @protocol.PendingOp,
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
fn AccountDocuments::accept_if_current(
  self : AccountDocuments,
  id : @protocol.DocumentId,
  operation : @protocol.PendingOp,
  request_hash~ : String,
) -> @d1.Statement raise {
  let creates_a_document = operation.base_revision ==
    @protocol.BaseRevision::zero() &&
    operation.content is Save(_, _)
  self.db.prepare(
    (
      #|INSERT INTO loomark_receipt (owner, operation_id, document_id, request_hash, revision)
      #|SELECT ?1, ?2, ?3, ?4, ?5 + 1
      #|WHERE (?6 AND NOT EXISTS (
      #|  SELECT 1 FROM loomark_document WHERE owner = ?1 AND id = ?3
      #|)) OR EXISTS (
      #|  SELECT 1 FROM loomark_document
      #|  WHERE owner = ?1 AND id = ?3 AND revision = ?5 AND deleted = 0
      #|)
      #|ON CONFLICT (owner, operation_id) DO NOTHING
    ),
    [
      self.owner,
      Text(operation.id.value()),
      Text(id.value()),
      Text(request_hash),
      Number(operation.base_revision.value()),
      sql_bool(creates_a_document),
    ],
  )
}

///|
fn AccountDocuments::write_if_accepted(
  self : AccountDocuments,
  id : @protocol.DocumentId,
  operation : @protocol.PendingOp,
  request_hash~ : String,
) -> @d1.Statement raise {
  let (text, preview, changed_at) : (@d1.Value, @d1.Value, @d1.Value) = match
    operation.content {
    Save(text, changed_at) =>
      (
        Text(text),
        Text(@lead.extract(text).primary),
        Number(changed_at.value()),
      )
    Delete => (Null, Null, Null)
  }
  self.db.prepare(
    (
      #|INSERT INTO loomark_document (owner, id, revision, text, preview, changed_at, deleted)
      #|SELECT ?1, ?2, ?3 + 1, ?4, ?5, ?6, ?4 IS NULL FROM loomark_receipt
      #|WHERE owner = ?1 AND operation_id = ?7 AND request_hash = ?8
      #|ON CONFLICT (owner, id) DO UPDATE SET
      #|  revision = excluded.revision, text = excluded.text, preview = excluded.preview,
      #|  changed_at = excluded.changed_at, deleted = excluded.deleted
      #|WHERE loomark_document.revision = ?3 AND loomark_document.deleted = 0
    ),
    [
      self.owner,
      Text(id.value()),
      Number(operation.base_revision.value()),
      text,
      preview,
      changed_at,
      Text(operation.id.value()),
      Text(request_hash),
    ],
  )
}

///|
fn AccountDocuments::receipt_for(
  self : AccountDocuments,
  operation : @protocol.PendingOp,
) -> @d1.Statement raise {
  self.db.prepare(
    "SELECT request_hash, revision FROM loomark_receipt WHERE owner = ?1 AND operation_id = ?2",
    [self.owner, Text(operation.id.value())],
  )
}

///|
/// Identifies the whole request, Change time included. Stored receipts depend
/// on this exact form.
async fn fingerprint(
  id : @protocol.DocumentId,
  operation : @protocol.PendingOp,
) -> String {
  let base_revision = Json(operation.base_revision.value())
  let request : Json = match operation.content {
    Save(text, changed_at) =>
      [Json(id.value()), base_revision, Json(text), Json(changed_at.value())]
    Delete => [Json(id.value()), base_revision, Json::null()]
  }
  @crypto.sha256(request.stringify())
}

///|
fn sql_bool(value : Bool) -> @d1.Value {
  Number(if value { 1.0 } else { 0.0 })
}
