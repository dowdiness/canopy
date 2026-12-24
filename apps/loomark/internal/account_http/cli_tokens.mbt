///|
#derive(Eq, Debug)
pub(all) enum TokenFailure {
  /// The browser's sign-in ended or now belongs to another account.
  AccountChanged
  LimitReached
  NotFound
  /// The server may or may not have done what was asked.
  Unconfirmed
}

///|
pub fn list_tokens(
  account : @protocol.AccountId,
  answered : @cmd.Emit[Result[Array[@cli_token.CliToken], TokenFailure]],
) -> @cmd.Cmd {
  ask(Get, "", account, "", @cli_token.decode_tokens, answered)
}

///|
pub fn create_token(
  account : @protocol.AccountId,
  request : @cli_token.TokenRequest,
  answered : @cmd.Emit[Result[@cli_token.IssuedToken, TokenFailure]],
) -> @cmd.Cmd {
  let body = request.encode().stringify()
  ask(Post, "", account, body, @cli_token.IssuedToken::decode, answered)
}

///|
pub fn revoke_token(
  account : @protocol.AccountId,
  id : String,
  answered : @cmd.Emit[Result[Unit, TokenFailure]],
) -> @cmd.Cmd {
  ask(Delete, "/\{id}", account, "", _ => Some(()), answered)
}

///|
fn[T] ask(
  verb : @async_http.RequestMethod,
  path : String,
  account : @protocol.AccountId,
  body : String,
  decode : (Json) -> T?,
  answered : @cmd.Emit[Result[T, TokenFailure]],
) -> @cmd.Cmd {
  op.request(
    CallOwnOrigin(origin => {
      let answer = try {
        let (response, data) = @async_http.request(
          "\{origin}/api/cli-tokens\{path}",
          verb,
          {
            "content-type": "application/json",
            "x-loomark-account": account.value(),
          },
          @utf8.encode(body),
        )
        let body = @utf8.decode(data.binary()[:])
        if response.code is (200..<300) {
          decode(@json.parse(body)).map_or(Err(Unconfirmed), value => Ok(value))
        } else {
          Err(failure(response.code, body))
        }
      } catch {
        _ => Err(TokenFailure::Unconfirmed)
      }
      answered(answer)
    }),
  )
}

///|
fn failure(status : Int32, body : String) -> TokenFailure {
  match (status, @protocol.decode_error_code(body)) {
    (401, _) | (409, Some("account_changed")) => AccountChanged
    (409, Some("token_limit_reached")) => LimitReached
    (404, Some("not_found")) => NotFound
    _ => Unconfirmed
  }
}
