///|
/// How long a command may wait for anything but a person.
const TIME_LIMIT_IN_MS : Int32 = 60_000

///|
/// Keep the token a person gives, once the server has accepted it. Until then
/// the credentials already on this device stay as they are.
pub async fn login(server : ServerAddress, file : CredentialsFile) -> Json {
  let entered = if typed_by_a_person() {
    ask_for_token(server)
  } else {
    within_time_limit(read_line)
  }
  within_time_limit(() => accept_token(entered, server, file))
}

///|
async fn accept_token(
  entered : String?,
  server : ServerAddress,
  file : CredentialsFile,
) -> Json {
  let text = entered.unwrap_or("").trim(chars=" \t\r\n\u{a0}").to_owned()
  guard text != "" else { raise Failed(NoToken) }
  guard @cli_token.Secret::parse(text) is Some(secret) else {
    raise Failed(NotAToken)
  }
  let holder = look_up_holder(server, secret)
  file.save({
    server,
    account: holder.account,
    token_id: holder.token.id,
    secret,
  })
  describe(server, holder, file)
}

///|
/// Afterwards this device has no secret, and the one it had no longer works.
/// When the server cannot confirm that, the secret stays, so that trying again
/// can still end it.
pub async fn logout(file : CredentialsFile) -> Json {
  within_time_limit(() => {
    if file.load() is Some(credentials) {
      revoke(credentials) catch {
        Failed(InvalidToken(_)) => ()
        error => raise error
      }
      file.remove()
    }
    { "status": "ok" }
  })
}

///|
pub async fn whoami(file : CredentialsFile) -> Json {
  within_time_limit(() => {
    guard file.load() is Some({ server, secret, .. }) else {
      raise Failed(NotLoggedIn)
    }
    describe(server, look_up_holder(server, secret), file)
  })
}

///|
fn describe(
  server : ServerAddress,
  holder : TokenHolder,
  file : CredentialsFile,
) -> Json raise {
  let expires_at = @time.unix(
    (holder.token.expires_at.value() / 1000.0).to_int64(),
  )
  {
    "status": "ok",
    "server": Json(server.value()),
    "account": Json(holder.name),
    "token": {
      "name": Json(holder.token.name),
      "scope": Json(holder.token.scope.name()),
      "expires_at": Json("\{expires_at.to_plain_date_time()}Z"),
    },
    "credentials": Json(file.path()),
  }
}

///|
async fn[X] within_time_limit(work : async () -> X) -> X {
  @async.with_timeout(TIME_LIMIT_IN_MS, work, error=Failed(TimedOut))
}
