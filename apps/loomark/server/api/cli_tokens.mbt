///|
const MAX_TOKEN_REQUEST_BYTES : Int32 = 1024

///|
async fn list_cli_tokens(
  tokens : @cli_tokens.CliTokens,
  account : @access.Account,
) -> @http.Response {
  let usable = tokens.usable_by(account, now=now())
  @http.Response::json({ "tokens": Json(usable.map(token_json)) })
}

///|
async fn create_cli_token(
  tokens : @cli_tokens.CliTokens,
  account : @access.Account,
  request : @http.Request,
) -> @http.Response {
  let body = read_json(
    request,
    max_bytes=MAX_TOKEN_REQUEST_BYTES,
    if_larger=InvalidRequest,
  )
  guard @cli_tokens.TokenRequest::read(body) is Some(token_request) else {
    raise @access.Refused(InvalidRequest)
  }
  match tokens.create(account, token_request, now=now()) {
    Created(token, secret) =>
      @http.Response::json(
        { "secret": Json(secret.reveal()), "token": token_json(token) },
        status=201,
      )
    LimitReached => raise @access.Refused(TokenLimitReached)
  }
}

///|
async fn revoke_cli_token(
  tokens : @cli_tokens.CliTokens,
  account : @access.Account,
  id : String,
) -> @http.Response {
  guard tokens.revoke(account, id~) else { raise @access.Refused(NotFound) }
  @http.Response::json({ "id": Json(id) })
}

///|
fn token_json(token : @access.CliToken) -> Json {
  {
    "id": Json(token.id),
    "name": Json(token.name),
    "scope": Json(@cli_tokens.scope_name(token.scope)),
    "createdAt": Json(token.created_at.0),
    "expiresAt": Json(token.expires_at.0),
    "lastUsedAt": token.last_used_at.map_or(Json::null(), at => Json(at.0)),
  }
}
