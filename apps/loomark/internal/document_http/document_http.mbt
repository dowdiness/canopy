///|
using @workspace {
  type AccountId,
  type DeliveryResult,
  type DiscoveryResult,
  type DocumentId,
  type PendingContent,
  type PendingOp,
  type RemoteDocument,
  type RemoteEntry,
  type RemoteResult,
  type SavedRevision,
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
  Deliver(AccountId, DocumentId, PendingOp, (DeliveryResult) -> @cmd.Cmd)
  Get(AccountId, DocumentId, (RemoteResult) -> @cmd.Cmd)
  Discover(AccountId, (DiscoveryResult) -> @cmd.Cmd)
}

///|
fn operation_json(op : PendingOp) -> String {
  @protocol.encode_mutation(op).stringify()
}

///|
fn error_code(body : String) -> String? {
  @protocol.decode_error_code(body)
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
  pending : PendingOp,
) -> SavedRevision? {
  @protocol.decode_receipt(body, doc_id, pending)
}

///|
fn remote_document(body : String, doc_id : DocumentId) -> RemoteDocument? {
  @protocol.decode_remote_document(body, doc_id)
}

///|
fn discovery_page(body : String, after : String?) -> @protocol.DiscoveryPage? {
  @protocol.decode_discovery_page(body, after)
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
  op : PendingOp,
) -> DeliveryResult noraise {
  try {
    let verb = if op.content is PendingContent::Save(_, _) {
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
      DeliveryResult::AccountChanged
    } else {
      match r.status() {
        200 =>
          receipt(r.body(), doc_id, op).map_or(DeliveryResult::Unavailable, rev => {
            DeliveryResult::Acknowledged(rev)
          })
        409 if error_code(r.body()) == Some("revision_conflict") =>
          DeliveryResult::RevisionConflict
        413 => DeliveryResult::DocumentTooLarge
        422 => DeliveryResult::OperationRejected
        _ => DeliveryResult::Unavailable
      }
    }
  } catch {
    _ => DeliveryResult::Unavailable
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
  operation : PendingOp,
  emit : @cmd.Emit[DeliveryResult],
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
