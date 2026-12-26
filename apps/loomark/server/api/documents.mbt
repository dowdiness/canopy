///|
async fn list_documents(
  documents : @document_store.AccountDocuments,
  request : @http.Request,
) -> @http.Response {
  let after = request
    .query("after")
    .map(cursor => {
      @protocol.DocumentId::parse(cursor) catch {
        _ => raise @access.Refused(InvalidCursor)
      }
    })
  let page = documents.page(after~)
  @http.Response::json(@protocol.encode_discovery_page(page))
}

///|
async fn open_document(
  documents : @document_store.AccountDocuments,
  id : @protocol.DocumentId,
) -> @http.Response {
  let document = documents.open(id)
  guard @protocol.encode_remote_document(id, document) is Some(body) else {
    raise @access.Refused(NotFound)
  }
  @http.Response::json(body)
}

///|
async fn change_document(
  documents : @document_store.AccountDocuments,
  id : @protocol.DocumentId,
  change : @access.DocumentChange,
  request : @http.Request,
) -> @http.Response {
  let body = read_json(
    request,
    max_bytes=@protocol.MAX_REQUEST_BYTES,
    if_larger=DocumentTooLarge,
  )
  guard @protocol.decode_operation(body, deleting=change is Delete)
    is Some(operation) else {
    raise @access.Refused(InvalidRequest)
  }
  if operation.change is (Create(text, _, ..) | Save(_, text, _)) &&
    @utf8.encode(text).length() > @protocol.MAX_TEXT_BYTES {
    raise @access.Refused(DocumentTooLarge)
  }
  match documents.commit(id, operation) {
    Accepted(revision) =>
      @http.Response::json(
        @protocol.encode_receipt({ id, operation_id: operation.id, revision, }),
      )
    RevisionConflict => raise @access.Refused(RevisionConflict)
    OperationIdReused => raise @access.Refused(OperationIdReused)
  }
}
