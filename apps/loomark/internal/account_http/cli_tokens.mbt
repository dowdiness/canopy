///|
#derive(Eq, Debug)
pub(all) enum Scope {
  Read
  ReadWrite
}

///|
/// A CLI token as the server lists it, with times in milliseconds since the
/// epoch. It never includes the secret.
#derive(Eq, Debug)
pub(all) struct CliToken {
  id : String
  name : String
  scope : Scope
  created_at : Double
  expires_at : Double
  last_used_at : Double?
}

///|
#derive(Eq, Debug)
pub(all) struct TokenChoices {
  name : String
  scope : Scope
  expires_in_days : Int32
}

///|
/// A new token with the secret that the server shows only once. It has no
/// Debug, so the secret cannot be logged by accident.
#derive(Eq)
pub(all) struct IssuedToken {
  token : CliToken
  secret : String
}

///|
#derive(Eq, Debug)
pub(all) enum TokenFailure {
  /// The browser's sign-in ended or now belongs to another account.
  AccountChanged
  LimitReached
  InvalidChoices
  NotFound
  /// The server may or may not have done what was asked.
  Unconfirmed
}

///|
priv enum TokenRequest {
  List((Result[Array[CliToken], TokenFailure]) -> @cmd.Cmd)
  Create(TokenChoices, (Result[IssuedToken, TokenFailure]) -> @cmd.Cmd)
  Revoke(String, (Result[Unit, TokenFailure]) -> @cmd.Cmd)
}

///|
extenum @cmd.Extension += {
  RequestTokens(@protocol.AccountId, TokenRequest)
}

///|
let tokens_op : @cmd.Op = @cmd.Op()..on_invoke((ext, ctx) => {
  guard ext is RequestTokens(account, request) else { raise @cmd.Unhandled }
  let url = @base_uri.origin_of_base_uri(ctx.get_base_uri()) + "/api/cli-tokens"
  @cmd.Async(() => {
    match request {
      List(done) => done(ask(url, Get, account, "", decode_tokens))
      Create(choices, done) =>
        done(
          ask(
            url,
            Post,
            account,
            encode_choices(choices).stringify(),
            decode_issued,
          ),
        )
      Revoke(id, done) =>
        done(ask("\{url}/\{id}", Delete, account, "", _ => Some(())))
    }
  })
})

///|
pub fn list_tokens(
  account : @protocol.AccountId,
  answered : @cmd.Emit[Result[Array[CliToken], TokenFailure]],
) -> @cmd.Cmd {
  tokens_op.request(RequestTokens(account, List(answer => answered(answer))))
}

///|
pub fn create_token(
  account : @protocol.AccountId,
  choices : TokenChoices,
  answered : @cmd.Emit[Result[IssuedToken, TokenFailure]],
) -> @cmd.Cmd {
  tokens_op.request(
    RequestTokens(account, Create(choices, answer => answered(answer))),
  )
}

///|
pub fn revoke_token(
  account : @protocol.AccountId,
  id : String,
  answered : @cmd.Emit[Result[Unit, TokenFailure]],
) -> @cmd.Cmd {
  tokens_op.request(
    RequestTokens(account, Revoke(id, answer => answered(answer))),
  )
}

///|
async fn[T] ask(
  url : String,
  verb : @async_http.RequestMethod,
  account : @protocol.AccountId,
  body : String,
  decode : (Json) -> T?,
) -> Result[T, TokenFailure] noraise {
  try {
    let (response, data) = @async_http.request(
      url,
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
    _ => Err(Unconfirmed)
  }
}

///|
fn failure(status : Int32, body : String) -> TokenFailure {
  match (status, @protocol.decode_error_code(body)) {
    (401, _) | (409, Some("account_changed")) => AccountChanged
    (409, Some("token_limit_reached")) => LimitReached
    (400, _) => InvalidChoices
    (404, _) => NotFound
    _ => Unconfirmed
  }
}

///|
fn encode_choices(choices : TokenChoices) -> Json {
  {
    "name": Json(choices.name),
    "scope": match choices.scope {
      Read => "read"
      ReadWrite => "read_write"
    },
    "expiresInDays": Json(choices.expires_in_days.to_double()),
  }
}

///|
fn decode_token(json : Json) -> CliToken? {
  guard json
    is {
      "id": String(id),
      "name": String(name),
      "scope": String("read" | "read_write" as scope),
      "createdAt": Number(created_at, ..),
      "expiresAt": Number(expires_at, ..),
      "lastUsedAt": Null
      | Number(_, ..) as last_used_at,
      ..
    } else {
    return None
  }
  Some({
    id,
    name,
    scope: if scope == "read" {
      Read
    } else {
      ReadWrite
    },
    created_at,
    expires_at,
    last_used_at: if last_used_at is Number(at, ..) {
      Some(at)
    } else {
      None
    },
  })
}

///|
fn decode_tokens(json : Json) -> Array[CliToken]? {
  guard json is { "tokens": Array(items), .. } else { return None }
  let tokens = items.filter_map(decode_token)
  if tokens.length() == items.length() {
    Some(tokens)
  } else {
    None
  }
}

///|
fn decode_issued(json : Json) -> IssuedToken? {
  guard json is { "token": token, "secret": String(secret), .. } &&
    decode_token(token) is Some(token) else {
    return None
  }
  Some({ token, secret, })
}
