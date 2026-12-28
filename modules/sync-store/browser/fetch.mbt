///|
pub struct FetchTransport {
  priv origin : String
  priv account_header : String
}

///|
pub fn FetchTransport::FetchTransport(
  origin~ : String,
  account_header~ : String,
) -> FetchTransport {
  { origin, account_header, }
}

///|
#external
priv type FetchResponse

///|
extern "js" fn ffi_fetch(
  url : String,
  http_method : String,
  account_header : String,
  account : String?,
  body : String?,
) -> @js_async.Promise[FetchResponse] =
  #| async (url, method, accountHeader, account, body) => {
  #|   const headers = {};
  #|   if (account !== undefined) { headers[accountHeader] = account; }
  #|   const init = { method, headers };
  #|   if (body !== undefined) { headers["Content-Type"] = "application/json"; init.body = body; }
  #|   const r = await fetch(url, init);
  #|   const text = new TextDecoder("utf-8", { fatal: true }).decode(await r.arrayBuffer());
  #|   return { status: r.status, body: text };
  #| }

///|
extern "js" fn FetchResponse::status(self : FetchResponse) -> Int32 = "r => r.status"

///|
extern "js" fn FetchResponse::body(self : FetchResponse) -> String = "r => r.body"

///|
#derive(FromJson)
priv struct AccountResponse {
  id : String
  name : String
}

///|
fn is_account_changed(r : FetchResponse) -> Bool {
  r.status() == 401 ||
  (
    r.status() == 409 &&
    @protocol.decode_error_code(r.body()) == Some("account_changed")
  )
}

///|
fn decode_account_result(status : Int32, body : String) -> @core.AccountResult {
  match status {
    200 => {
      let json = @json.parse(body) catch { _ => return AccountUnavailable }
      let a : AccountResponse = @json.from_json(json) catch {
        _ => return AccountUnavailable
      }
      let id = @protocol.AccountId::parse(a.id) catch {
        _ => return AccountUnavailable
      }
      Resolved(id, a.name)
    }
    401 => SignedOut
    _ => AccountUnavailable
  }
}

///|
pub impl @core.TransportDriver for FetchTransport with fn resolve_account(self) {
  let r = ffi_fetch(
    self.origin + "/api/account",
    "GET",
    self.account_header,
    None,
    None,
  ).wait() catch {
    _ => return AccountUnavailable
  }
  decode_account_result(r.status(), r.body())
}

///|
pub impl @core.TransportDriver for FetchTransport with fn sign_out(self) {
  let r = ffi_fetch(
    self.origin + "/api/auth/sign-out",
    "POST",
    self.account_header,
    None,
    Some("{}"),
  ).wait() catch {
    _ => return false
  }
  r.status() is (200..<300)
}

///|
pub impl @core.TransportDriver for FetchTransport with fn discover(
  self,
  account,
) {
  let documents : Array[@protocol.RemoteEntry] = []
  let mut after : String? = None
  while true {
    let suffix = after.map(c => "?after=" + c).unwrap_or("")
    let r = ffi_fetch(
      self.origin + "/api/documents" + suffix,
      "GET",
      self.account_header,
      Some(account.value()),
      None,
    ).wait() catch {
      _ => return Unavailable
    }
    if is_account_changed(r) {
      return AccountChanged
    }
    guard r.status() == 200 &&
      @protocol.decode_discovery_page(r.body(), after) is Some(page) else {
      return Unavailable
    }
    documents.append(page.documents)
    match page.next {
      Some(next) => after = Some(next)
      None => return Discovered(documents)
    }
  }
  Unavailable
}

///|
pub impl @core.TransportDriver for FetchTransport with fn fetch(
  self,
  account,
  doc_id,
) {
  let r = ffi_fetch(
    self.origin + "/api/documents/" + doc_id.value(),
    "GET",
    self.account_header,
    Some(account.value()),
    None,
  ).wait() catch {
    _ => return Unavailable
  }
  if is_account_changed(r) {
    AccountChanged
  } else if r.status() == 200 &&
    @protocol.decode_remote_document(r.body(), doc_id) is Some(d) {
    Found(d)
  } else {
    Unavailable
  }
}

///|
pub impl @core.TransportDriver for FetchTransport with fn deliver(
  self,
  account,
  doc_id,
  operation,
) {
  let verb = if operation.change is Delete(_) { "DELETE" } else { "PUT" }
  let r = ffi_fetch(
    self.origin + "/api/documents/" + doc_id.value(),
    verb,
    self.account_header,
    Some(account.value()),
    Some(@protocol.encode_operation(operation).stringify()),
  ).wait() catch {
    _ => return Unavailable
  }
  if is_account_changed(r) {
    AccountChanged
  } else {
    match r.status() {
      200 =>
        @protocol.decode_receipt(r.body(), doc_id, operation).map_or(
          @core.DeliveryResult::Unavailable,
          rev => @core.DeliveryResult::Acknowledged(rev),
        )
      409 if @protocol.decode_error_code(r.body()) == Some("revision_conflict") =>
        Refused
      // Its receipt has another form, so an earlier attempt may have arrived.
      422 if @protocol.decode_error_code(r.body()) ==
        Some("operation_id_reused") => Refused
      413 => DocumentTooLarge
      _ => Unavailable
    }
  }
}
