///|
/// How long a command may take, apart from waiting for a person to type.
const TIME_LIMIT_IN_MS : Int32 = 60_000

///|
/// Keep the token a person gives, once the server has accepted it. Until then
/// the credentials already on this device stay as they are.
pub async fn login(
  server : ServerAddress,
  file : CredentialsFile,
) -> Map[String, Json] {
  guard stdin_is_terminal() else {
    return within_time_limit(() => accept_token(read_line(), server, file))
  }
  guard hide_typing() else { raise Failed(TypingNotHidden) }
  defer show_typing()
  // The person may still have to create the token in a browser.
  let entered = ask_for_token(server)
  within_time_limit(() => accept_token(entered, server, file))
}

///|
async fn accept_token(
  entered : String?,
  server : ServerAddress,
  file : CredentialsFile,
) -> Map[String, Json] {
  // \u{1a} is Ctrl-Z, which does not suspend while typing is hidden.
  let text = entered.unwrap_or("").trim(chars=" \t\r\n\u{a0}\u{1a}").to_owned()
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
pub async fn logout(file : CredentialsFile) -> Map[String, Json] {
  within_time_limit(() => {
    let was_used = @fs.exists(file.folder) catch { _ => true }
    guard was_used else { return {} }
    file.take_turn(() => {
      if file.load() is Some(credentials) {
        revoke(credentials) catch {
          Failed(InvalidToken(_)) => ()
          error => raise error
        }
      }
      file.remove()
    })
    {}
  })
}

///|
/// Reach the server as the account this device is logged in to.
pub async fn connect(file : CredentialsFile) -> Connection {
  guard file.load() is Some({ server, secret, .. }) else {
    raise Failed(NotLoggedIn)
  }
  let holder = look_up_holder(server, secret)
  {
    server,
    account: holder.account,
    can_send: holder.token.scope is ReadWrite,
    secret,
  }
}

///|
pub async fn whoami(file : CredentialsFile) -> Map[String, Json] {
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
) -> Map[String, Json] {
  {
    "server": Json(server.value()),
    "account": Json(holder.name),
    "token": {
      "name": Json(holder.token.name),
      "scope": Json(holder.token.scope.name()),
      "expires_at": Json(holder.expires_at),
    },
    "credentials": Json(file.path()),
  }
}

///|
/// No command may keep its caller waiting for longer than this.
pub async fn[X] within_time_limit(work : async () -> X) -> X {
  @async.with_timeout(TIME_LIMIT_IN_MS, work, error=Failed(TimedOut))
}
