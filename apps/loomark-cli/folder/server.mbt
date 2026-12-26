///|
/// The documents of an account, as its server has them.
priv struct Server(@account.Connection)

///|
fn Server::misunderstood(self : Server, status : Int32) -> Error {
  @account.Failed(UnexpectedReply(self.0.server, status~))
}

///|
impl Cloud for Server with fn list(self) {
  let entries = []
  let mut after : String? = None
  while true {
    let query = match after {
      None => ""
      Some(cursor) => "?after=\{cursor}"
    }
    let (status, body) = self.0.ask(Get, "/api/documents\{query}")
    guard status == 200 &&
      @protocol.decode_discovery_page(body, after) is Some({ documents, next, }) else {
      raise self.misunderstood(status)
    }
    entries.append(documents)
    guard next is Some(_) else { break }
    after = next
  }
  entries
}

///|
impl Cloud for Server with fn open(self, id) {
  let (status, body) = self.0.ask(Get, "/api/documents/\{id.value()}")
  match status {
    200 if @protocol.decode_remote_document(body, id) is Some(document) =>
      document
    404 if @protocol.decode_error_code(body) == Some("not_found") => Missing
    _ => raise self.misunderstood(status)
  }
}

///|
impl Cloud for Server with fn send(self, id, operation) {
  let verb : @http.RequestMethod = match operation.change {
    Delete(_) => Delete
    Create(_, _, ..) | Save(_, _, _) | Move(_, _) => Put
  }
  let (status, body) = self.0.ask(
    verb,
    "/api/documents/\{id.value()}",
    body=@protocol.encode_operation(operation),
  )
  match (status, @protocol.decode_error_code(body)) {
    (200, _) if @protocol.decode_receipt(body, id, operation) is Some(revision) =>
      Some(revision)
    (409, Some("revision_conflict")) | (422, Some("operation_id_reused")) =>
      None
    _ => raise self.misunderstood(status)
  }
}
