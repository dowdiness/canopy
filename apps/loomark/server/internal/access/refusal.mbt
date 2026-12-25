///|
/// Why Loomark turned a request away.
#derive(Eq, Debug)
pub(all) enum Refusal {
  NotFound
  MethodNotAllowed(allow~ : String)
  SignInRequired
  InvalidToken
  AccountChanged
  ReadOnlyToken
  TokenCannotManageTokens
  OriginNotAllowed
  TokenLimitReached
  RevisionConflict
  OperationIdReused
  InvalidCursor
  InvalidRequest
  JsonRequired
  DocumentTooLarge
}

///|
pub(all) suberror Refused {
  Refused(Refusal)
}

///|
/// HTTP status and the stable error code clients branch on.
pub fn Refusal::status_and_code(self : Refusal) -> (Int32, String) {
  match self {
    NotFound => (404, "not_found")
    MethodNotAllowed(_) => (405, "method_not_allowed")
    SignInRequired => (401, "sign_in_required")
    InvalidToken => (401, "invalid_token")
    AccountChanged => (409, "account_changed")
    ReadOnlyToken => (403, "read_only_token")
    TokenCannotManageTokens => (403, "token_cannot_manage_tokens")
    OriginNotAllowed => (403, "origin_not_allowed")
    TokenLimitReached => (409, "token_limit_reached")
    RevisionConflict => (409, "revision_conflict")
    OperationIdReused => (422, "operation_id_reused")
    InvalidCursor => (400, "invalid_cursor")
    InvalidRequest => (400, "invalid_request")
    JsonRequired => (415, "json_required")
    DocumentTooLarge => (413, "document_too_large")
  }
}

///|
/// The headers HTTP requires beside a 401 or a 405.
pub fn Refusal::headers(self : Refusal) -> Map[String, String] {
  match self {
    SignInRequired => { "WWW-Authenticate": "Bearer" }
    InvalidToken => { "WWW-Authenticate": "Bearer error=\"invalid_token\"" }
    MethodNotAllowed(allow~) => { "Allow": allow }
    _ => {}
  }
}
