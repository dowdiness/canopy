///|
using @source_repository {
  type AccountId,
  type ChangeTime,
  type DocumentId,
  type PendingContent,
  type PendingOperation,
  type RemoteDocument,
  type RemoteEntry,
  type SavedRevision,
}

///|
#derive(Eq, Debug)
pub(all) enum RemoteResult {
  Found(RemoteDocument)
  AccountChanged
  Unavailable
}

///|
#derive(Eq, Debug)
pub(all) enum DiscoveryResult {
  Discovered(Array[RemoteEntry])
  AccountChanged
  Unavailable
}

///|
#external
priv type CompleteResponse

///|
extern "js" fn complete_fetch(
  url : String,
  http_method : String,
  account : String,
  body : String?,
) -> @js_async.Promise[CompleteResponse] =
  #| async (url, method, account, body) => {
  #|   const headers = { "X-Loomark-Account": account };
  #|   const init = { method, headers };
  #|   if (body !== undefined) { headers["Content-Type"] = "application/json"; init.body = body; }
  #|   const r = await fetch(url, init);
  #|   const text = new TextDecoder("utf-8", { fatal: true }).decode(await r.arrayBuffer());
  #|   return { status: r.status, body: text };
  #| }

///|
extern "js" fn CompleteResponse::status(self : CompleteResponse) -> Int32 = "r => r.status"

///|
extern "js" fn CompleteResponse::body(self : CompleteResponse) -> String = "r => r.body"

///|
extenum @cmd.Extension += {
  Deliver(
    AccountId,
    DocumentId,
    PendingOperation,
    (@replication.DeliveryResult) -> @cmd.Cmd,
  )
  Get(AccountId, DocumentId, (RemoteResult) -> @cmd.Cmd)
  Discover(AccountId, (DiscoveryResult) -> @cmd.Cmd)
}

///|
fn operation_json(op : PendingOperation) -> String {
  let payload : Json = match op.content() {
    PendingContent::Save(c) =>
      {
        "operationId": Json(op.operation_id().value()),
        "baseRevision": Json(op.base_revision()),
        "text": Json(c.text()),
        "changedAt": Json(c.changed_at().value()),
      }
    Delete =>
      {
        "operationId": Json(op.operation_id().value()),
        "baseRevision": Json(op.base_revision()),
      }
  }
  payload.stringify()
}

///|
fn error_code(body : String) -> String? {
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
fn is_account_changed(r : CompleteResponse) -> Bool {
  r.status() == 401 ||
  (r.status() == 409 && error_code(r.body()) == Some("account_changed"))
}

///|
fn receipt(
  body : String,
  doc_id : DocumentId,
  pending : PendingOperation,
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
      op == pending.operation_id().value() else {
      return None
    }
    let revision = SavedRevision::parse(rev)
    if revision.value() == pending.base_revision() + 1.0 {
      Some(revision)
    } else {
      None
    }
  } catch {
    _ => None
  }
}

///|
fn remote_document(body : String, doc_id : DocumentId) -> RemoteDocument? {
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
      } if f.length() == 5 && id == doc_id.value() =>
        Some(
          Present(
            SavedRevision::parse(rev),
            @source_repository.Content(text, ChangeTime::parse(t)),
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
priv struct DiscoveryPage {
  documents : Array[RemoteEntry]
  next : String?
}

///|
fn discovery_page(body : String, after : String?) -> DiscoveryPage? {
  try {
    guard @json.parse(body) is Object(f) &&
      f.length() == 2 &&
      f is { "documents": Array(docs), "next": next_json, .. } else {
      return None
    }
    let parsed : Array[RemoteEntry] = []
    let mut prev = after
    for v in docs {
      guard v is Object(e) else { return None }
      let (raw_id, entry) = match e {
        {
          "id": String(raw_id),
          "revision": Number(raw_rev, ..),
          "deleted": False,
          "preview": String(preview),
          "changedAt": Number(t, ..),
          ..
        } if e.length() == 5 &&
          preview.char_length() <= 80 &&
          prev.map(p => p < raw_id).unwrap_or(true) =>
          (
            raw_id,
            RemoteEntry::Present(
              DocumentId::parse(raw_id),
              SavedRevision::parse(raw_rev),
              preview,
              ChangeTime::parse(t),
            ),
          )
        {
          "id": String(raw_id),
          "revision": Number(raw_rev, ..),
          "deleted": True,
          ..
        } if e.length() == 3 && prev.map(p => p < raw_id).unwrap_or(true) =>
          (
            raw_id,
            RemoteEntry::Deleted(
              DocumentId::parse(raw_id),
              SavedRevision::parse(raw_rev),
            ),
          )
        _ => return None
      }
      parsed.push(entry)
      prev = Some(raw_id)
    }
    match next_json {
      Null => Some({ documents: parsed, next: None, })
      String(next) if !docs.is_empty() && prev == Some(next) =>
        Some({ documents: parsed, next: Some(next), })
      _ => None
    }
  } catch {
    _ => None
  }
}

///|
async fn request_discovery(
  origin : String,
  account : AccountId,
) -> DiscoveryResult noraise {
  try {
    let documents : Array[RemoteEntry] = []
    let mut after : String? = None
    while true {
      let suffix = after.map(c => "?after=" + c).unwrap_or("")
      let r = complete_fetch(
        origin + "/api/documents" + suffix,
        "GET",
        account.value(),
        None,
      ).wait()
      if is_account_changed(r) {
        return AccountChanged
      }
      guard r.status() == 200 && discovery_page(r.body(), after) is Some(page) else {
        return Unavailable
      }
      documents.append(page.documents)
      match page.next {
        Some(next) => after = Some(next)
        None => return Discovered(documents)
      }
    }
    DiscoveryResult::Unavailable
  } catch {
    _ => DiscoveryResult::Unavailable
  } noraise {
    r => r
  }
}

///|
async fn request_remote(
  origin : String,
  account : AccountId,
  doc_id : DocumentId,
) -> RemoteResult noraise {
  try {
    let r = complete_fetch(
      origin + "/api/documents/" + doc_id.value(),
      "GET",
      account.value(),
      None,
    ).wait()
    if is_account_changed(r) {
      RemoteResult::AccountChanged
    } else if r.status() == 200 && remote_document(r.body(), doc_id) is Some(d) {
      Found(d)
    } else {
      RemoteResult::Unavailable
    }
  } catch {
    _ => RemoteResult::Unavailable
  } noraise {
    r => r
  }
}

///|
async fn request(
  origin : String,
  account : AccountId,
  doc_id : DocumentId,
  op : PendingOperation,
) -> @replication.DeliveryResult noraise {
  try {
    let verb = if op.content() is PendingContent::Save(_) {
      "PUT"
    } else {
      "DELETE"
    }
    let r = complete_fetch(
      origin + "/api/documents/" + doc_id.value(),
      verb,
      account.value(),
      Some(operation_json(op)),
    ).wait()
    if is_account_changed(r) {
      @replication.AccountChanged
    } else {
      match r.status() {
        200 =>
          receipt(r.body(), doc_id, op).map_or(@replication.Unavailable, rev => {
            @replication.Acknowledged(rev)
          })
        409 if error_code(r.body()) == Some("revision_conflict") =>
          @replication.RevisionConflict
        413 => @replication.DocumentTooLarge
        422 => @replication.OperationRejected
        _ => @replication.Unavailable
      }
    }
  } catch {
    _ => @replication.Unavailable
  } noraise {
    r => r
  }
}

///|
let op : @cmd.Op = @cmd.Op()
  ..on_debug(ext => {
    match ext {
      Get(_, _, _) => @debug.Repr("DocumentGet")
      _ => raise @cmd.Unhandled
    }
  })
  ..on_invoke((ext, ctx) => {
    let origin = @base_uri.origin_of_base_uri(ctx.get_base_uri())
    match ext {
      Deliver(acc, id, op, done) =>
        @cmd.Async(() => done(request(origin, acc, id, op)))
      Get(acc, id, done) =>
        @cmd.Async(() => done(request_remote(origin, acc, id)))
      Discover(acc, done) =>
        @cmd.Async(() => done(request_discovery(origin, acc)))
      _ => raise @cmd.Unhandled
    }
  })

///|
pub fn deliver(
  account : AccountId,
  document_id : DocumentId,
  operation : PendingOperation,
  emit : @cmd.Emit[@replication.DeliveryResult],
) -> @cmd.Cmd {
  op.request(Deliver(account, document_id, operation, r => emit(r)))
}

///|
pub fn get(
  account : AccountId,
  document_id : DocumentId,
  emit : @cmd.Emit[RemoteResult],
) -> @cmd.Cmd {
  op.request(Get(account, document_id, r => emit(r)))
}

///|
pub fn discover(
  account : AccountId,
  emit : @cmd.Emit[DiscoveryResult],
) -> @cmd.Cmd {
  op.request(Discover(account, r => emit(r)))
}
