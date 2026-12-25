///|
/// What the server says about the token it was shown.
priv struct TokenHolder {
  account : @protocol.AccountId
  name : String
  token : @cli_token.CliToken
  /// `token.expires_at` as a date and time.
  expires_at : String
}

///|
/// A server that knows this device, and the account it acts for.
pub struct Connection {
  server : ServerAddress
  account : @protocol.AccountId
  /// Whether the token may change documents.
  can_send : Bool
  priv secret : @cli_token.Secret
}

///|
/// The status and the text of an answer. A server that is away, and a token
/// that ended, are failures of their own.
pub async fn Connection::ask(
  self : Connection,
  verb : @http.RequestMethod,
  path : String,
  body? : Json,
) -> (Int32, String) {
  ask(self.server, verb, path, secret=self.secret, account=self.account, body?)
}

///|
async fn ask(
  server : ServerAddress,
  verb : @http.RequestMethod,
  path : String,
  secret~ : @cli_token.Secret,
  account? : @protocol.AccountId,
  body? : Json,
) -> (Int32, String) {
  let headers : Map[@http.CaseInsensitiveString, String] = {
    "Authorization": "Bearer \{secret.reveal()}",
  }
  if account is Some(account) {
    headers["X-Loomark-Account"] = account.value()
  }
  let sent = match body {
    None => ""
    Some(body) => {
      headers["Content-Type"] = "application/json"
      body.stringify()
    }
  }
  let (response, body) = @http.request(
    server.value() + path,
    verb,
    headers,
    sent,
  ) catch {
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
  try {
    let expires_at = @time.unix((token.expires_at.value() / 1000.0).to_int64())
    Some({
      account: @protocol.AccountId::parse(id),
      name,
      token,
      expires_at: "\{expires_at.to_plain_date_time()}Z",
    })
  } catch {
    _ => None
  }
}

///|
/// Some other page may answer 200 as well, so only the server's own answer
/// counts: the secret is forgotten next.
async fn revoke(credentials : Credentials) -> Unit {
  let { server, account, token_id, secret, } = credentials
  let (status, body) = ask(
    server,
    Delete,
    "/api/cli-tokens/\{token_id}",
    secret~,
    account~,
  )
  let answer = @json.parse(body) catch { _ => Json::null() }
  guard status == 200 && answer is { "id": String(id), .. } && id == token_id else {
    raise Failed(UnexpectedReply(server, status~))
  }
}
