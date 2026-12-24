///|
/// Better Auth owns authentication. This adapter owns HTTP admission and wire
/// encoding; the document store owns storage and revision/receipt semantics.
#export_name("document_request")
pub fn document_request(
  request : @http.Request,
  db : @d1.Database,
  owner : String,
  origin : String,
) -> @js_async.Promise[@http.Response] {
  @js_async.Promise::from_async(() => handle_request(request, db, owner, origin))
}

///|
fn error_response(code : String, status : Int32) -> @http.Response raise {
  @http.Response::json(@protocol.encode_error_code(code), status~)
}

///|
async fn handle_request(
  request : @http.Request,
  db : @d1.Database,
  owner : String,
  origin : String,
) -> @http.Response {
  if request.header("X-Loomark-Account") != Some(owner) {
    return error_response("account_changed", 409)
  }
  let documents = @document_store.AccountDocuments(
    db,
    @protocol.AccountId::parse(owner),
  )
  let path = request.path()
  let verb = request.verb()
  if path == "/api/documents" && verb == "GET" {
    let after = match request.query("after") {
      None => None
      Some(cursor) => {
        let parsed = @protocol.DocumentId::parse(cursor) catch {
          _ => return error_response("invalid_cursor", 400)
        }
        Some(parsed)
      }
    }
    return @http.Response::json(
      @protocol.encode_discovery_page(documents.page(after~)),
    )
  }
  guard path.strip_prefix("/api/documents/") is Some(raw_id) else {
    return error_response("not_found", 404)
  }
  let id = @protocol.DocumentId::parse(raw_id.to_owned()) catch {
    _ => return error_response("not_found", 404)
  }
  if verb == "GET" {
    return match @protocol.encode_remote_document(id, documents.open(id)) {
      Some(body) => @http.Response::json(body)
      None => error_response("not_found", 404)
    }
  }
  if verb != "PUT" && verb != "DELETE" {
    return error_response("method_not_allowed", 405)
  }
  if request.header("Origin") != Some(origin) {
    return error_response("origin_not_allowed", 403)
  }
  let content_type = request.header("Content-Type").unwrap_or("")
  if content_type.split(";").next().unwrap_or("").trim() != "application/json" {
    return error_response("json_required", 415)
  }
  let text = request.read_text(max_bytes=@protocol.MAX_REQUEST_BYTES) catch {
    @http.BodyError::TooLarge =>
      return error_response("document_too_large", 413)
    _ => return error_response("invalid_request", 400)
  }
  let body = @json.parse(text) catch {
    _ => return error_response("invalid_request", 400)
  }
  guard @protocol.decode_mutation(body, deleting=verb == "DELETE")
    is Some(operation) else {
    return error_response("invalid_request", 400)
  }
  if operation.content is Save(text, _) &&
    @utf8.encode(text).length() > @protocol.MAX_TEXT_BYTES {
    return error_response("document_too_large", 413)
  }
  match documents.commit(id, operation) {
    Accepted(revision) =>
      @http.Response::json(
        @protocol.encode_receipt({ id, operation_id: operation.id, revision, }),
      )
    RevisionConflict => error_response("revision_conflict", 409)
    OperationIdReused => error_response("operation_id_reused", 422)
  }
}
