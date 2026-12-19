///|
#derive(Eq, Debug)
pub(all) enum RemoteResult {
  Found(@source_repository.RemoteDocument)
  AccountChanged
  Unavailable
}

///|
#derive(Eq, Debug)
pub(all) enum DiscoveryResult {
  Discovered(Array[@source_repository.RemoteEntry])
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
    @source_repository.AccountId,
    @source_repository.DocumentId,
    @source_repository.PendingOperation,
    (@replication.DeliveryResult) -> @cmd.Cmd,
  )
  Get(
    @source_repository.AccountId,
    @source_repository.DocumentId,
    (RemoteResult) -> @cmd.Cmd,
  )
  Discover(@source_repository.AccountId, (DiscoveryResult) -> @cmd.Cmd)
}

///|
fn operation_json(op : @source_repository.PendingOperation) -> String {
  let fields : Map[String, Json] = {
    "operationId": op.operation_id().value(),
    "baseRevision": op.base_revision(),
  }
  if op.content() is @source_repository.PendingContent::Save(c) {
    fields["text"] = Json(c.text())
    fields["changedAt"] = Json(c.changed_at().value())
  }
  Json::object(fields).stringify()
}

///|
fn parse_obj(body : String) -> Map[String, Json]? {
  let v = @json.parse(body) catch { _ => return None }
  if v is Json::Object(fields) {
    Some(fields)
  } else {
    None
  }
}

///|
fn error_code(body : String) -> String? {
  guard parse_obj(body) is Some(f) &&
    f.length() == 1 &&
    f.get("error") is Some(Json::String(code)) else {
    return None
  }
  Some(code)
}

///|
fn is_account_changed(r : CompleteResponse) -> Bool {
  r.status() == 401 ||
  (r.status() == 409 && error_code(r.body()) == Some("account_changed"))
}

///|
fn receipt(
  body : String,
  doc_id : @source_repository.DocumentId,
  pending : @source_repository.PendingOperation,
) -> @source_repository.SavedRevision? {
  guard parse_obj(body) is Some(f) &&
    f.length() == 3 &&
    f.get("id") is Some(Json::String(id)) &&
    f.get("operationId") is Some(Json::String(op)) &&
    f.get("revision") is Some(Json::Number(rev, ..)) &&
    id == doc_id.value() &&
    op == pending.operation_id().value() else {
    return None
  }
  let revision = @source_repository.SavedRevision::parse(rev) catch {
    _ => return None
  }
  if revision.value() == pending.base_revision() + 1.0 {
    Some(revision)
  } else {
    None
  }
}

///|
fn remote_document(
  body : String,
  doc_id : @source_repository.DocumentId,
) -> @source_repository.RemoteDocument? {
  guard parse_obj(body) is Some(f) &&
    f.get("id") is Some(Json::String(id)) &&
    id == doc_id.value() &&
    f.get("revision") is Some(Json::Number(rev, ..)) else {
    return None
  }
  let revision = @source_repository.SavedRevision::parse(rev) catch {
    _ => return None
  }
  match (f.get("deleted"), f.get("text"), f.get("changedAt"), f.length()) {
    (Some(Json::False), Some(Json::String(text)), Some(Json::Number(t, ..)), 5) => {
      let at = @source_repository.ChangeTime::parse(t) catch {
        _ => return None
      }
      Some(
        @source_repository.RemoteDocument::Present(
          revision,
          @source_repository.Content(text, at),
        ),
      )
    }
    (Some(Json::True), Some(Json::Null), None, 4) =>
      Some(@source_repository.RemoteDocument::Deleted(revision))
    _ => None
  }
}

///|
priv struct DiscoveryPage {
  documents : Array[@source_repository.RemoteEntry]
  next : String?
}

///|
fn discovery_page(body : String, after : String?) -> DiscoveryPage? {
  guard parse_obj(body) is Some(f) &&
    f.length() == 2 &&
    f.get("documents") is Some(Json::Array(docs)) else {
    return None
  }
  let parsed : Array[@source_repository.RemoteEntry] = []
  let mut prev = after
  for v in docs {
    guard v is Json::Object(e) &&
      e.get("id") is Some(Json::String(raw_id)) &&
      e.get("revision") is Some(Json::Number(raw_rev, ..)) &&
      prev.map(p => p < raw_id).unwrap_or(true) else {
      return None
    }
    let id = @source_repository.DocumentId::parse(raw_id) catch {
      _ => return None
    }
    let rev = @source_repository.SavedRevision::parse(raw_rev) catch {
      _ => return None
    }
    let entry = match
      (e.get("deleted"), e.get("preview"), e.get("changedAt"), e.length()) {
      (
        Some(Json::False),
        Some(Json::String(preview)),
        Some(Json::Number(t, ..)),
        5,
      ) if preview.char_length() <= 80 => {
        let at = @source_repository.ChangeTime::parse(t) catch {
          _ => return None
        }
        @source_repository.RemoteEntry::Present(id, rev, preview, at)
      }
      (Some(Json::True), None, None, 3) =>
        @source_repository.RemoteEntry::Deleted(id, rev)
      _ => return None
    }
    parsed.push(entry)
    prev = Some(raw_id)
  }
  match f.get("next") {
    Some(Json::Null) => Some({ documents: parsed, next: None, })
    Some(Json::String(next)) if !docs.is_empty() && prev == Some(next) =>
      Some({ documents: parsed, next: Some(next), })
    _ => None
  }
}

///|
async fn request_discovery(
  origin : String,
  account : @source_repository.AccountId,
) -> DiscoveryResult noraise {
  try {
    let documents : Array[@source_repository.RemoteEntry] = []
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
  account : @source_repository.AccountId,
  doc_id : @source_repository.DocumentId,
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
  account : @source_repository.AccountId,
  doc_id : @source_repository.DocumentId,
  op : @source_repository.PendingOperation,
) -> @replication.DeliveryResult noraise {
  try {
    let verb = if op.content() is @source_repository.PendingContent::Save(_) {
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
  account : @source_repository.AccountId,
  document_id : @source_repository.DocumentId,
  operation : @source_repository.PendingOperation,
  emit : @cmd.Emit[@replication.DeliveryResult],
) -> @cmd.Cmd {
  op.request(Deliver(account, document_id, operation, r => emit(r)))
}

///|
pub fn get(
  account : @source_repository.AccountId,
  document_id : @source_repository.DocumentId,
  emit : @cmd.Emit[RemoteResult],
) -> @cmd.Cmd {
  op.request(Get(account, document_id, r => emit(r)))
}

///|
pub fn discover(
  account : @source_repository.AccountId,
  emit : @cmd.Emit[DiscoveryResult],
) -> @cmd.Cmd {
  op.request(Discover(account, r => emit(r)))
}
