///|
/// What the server says about the token it was shown.
priv struct TokenHolder {
  account : @protocol.AccountId
  name : String
  token : @cli_token.CliToken
}

///|
async fn ask(
  server : ServerAddress,
  verb : @http.RequestMethod,
  path : String,
  secret~ : @cli_token.Secret,
  account? : @protocol.AccountId,
) -> (Int32, String) {
  let headers : Map[@http.CaseInsensitiveString, String] = {
    "Authorization": "Bearer \{secret.reveal()}",
  }
  if account is Some(account) {
    headers["X-Loomark-Account"] = account.value()
  }
  let (response, body) = @http.request(server.value() + path, verb, headers, "") catch {
    error =>
      raise Failed(ServerUnavailable(server, detail=@debug.to_string(error)))
  }
  if response.code >= 500 {
    raise Failed(ServerUnavailable(server, detail="status \{response.code}"))
  }
  let text = body.text() catch {
    _ => raise Failed(UnexpectedReply(server, status=response.code))
  }
  if response.code == 401 &&
    @protocol.decode_error_code(text) == Some("invalid_token") {
    raise Failed(InvalidToken(server))
  }
  (response.code, text)
}

///|
async fn look_up_holder(
  server : ServerAddress,
  secret : @cli_token.Secret,
) -> TokenHolder {
  let (status, body) = ask(server, Get, "/api/account", secret~)
  guard status == 200 && TokenHolder::decode(body) is Some(holder) else {
    raise Failed(UnexpectedReply(server, status~))
  }
  holder
}

///|
fn TokenHolder::decode(body : String) -> TokenHolder? {
  let json = @json.parse(body) catch { _ => return None }
  guard json is { "id": String(id), "name": String(name), "token": token, .. } &&
    @cli_token.CliToken::decode(token) is Some(token) else {
    return None
  }
  let account = @protocol.AccountId::parse(id) catch { _ => return None }
  Some({ account, name, token, })
}

///|
async fn revoke(credentials : Credentials) -> Unit {
  let { server, account, token_id, secret, } = credentials
  let (status, _) = ask(
    server,
    Delete,
    "/api/cli-tokens/\{token_id}",
    secret~,
    account~,
  )
  guard status == 200 else { raise Failed(UnexpectedReply(server, status~)) }
}
