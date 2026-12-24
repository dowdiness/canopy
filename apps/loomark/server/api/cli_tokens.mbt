///|
const MAX_TOKEN_REQUEST_BYTES : Int32 = 1024

///|
async fn list_cli_tokens(tokens : @cli_tokens.AccountTokens) -> @http.Response {
  @http.Response::json(@cli_token.encode_tokens(tokens.usable(now=now())))
}

///|
async fn create_cli_token(
  tokens : @cli_tokens.AccountTokens,
  request : @http.Request,
) -> @http.Response {
  let body = read_json(
    request,
    max_bytes=MAX_TOKEN_REQUEST_BYTES,
    if_larger=InvalidRequest,
  )
  guard @cli_token.TokenRequest::decode(body) is Some(token_request) else {
    raise @access.Refused(InvalidRequest)
  }
  guard tokens.create(token_request, now=now()) is Some(issued) else {
    raise @access.Refused(TokenLimitReached)
  }
  @http.Response::json(issued.encode(), status=201)
}

///|
async fn revoke_cli_token(
  tokens : @cli_tokens.AccountTokens,
  id : String,
) -> @http.Response {
  guard tokens.revoke(id~) else { raise @access.Refused(NotFound) }
  @http.Response::json({ "id": Json(id) })
}
