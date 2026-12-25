///|
/// Why an account command could not finish.
#derive(Eq, Debug)
pub(all) enum Problem {
  NotLoggedIn
  NoToken
  NotAToken
  TypingNotHidden
  InvalidToken(ServerAddress)
  ServerUnavailable(ServerAddress, detail~ : String)
  TimedOut
  UnexpectedReply(ServerAddress, status~ : Int32)
  NoCredentialsFolder
  CredentialsUnreadable(path~ : String)
  CredentialsNotChanged(folder~ : String, detail~ : String)
}

///|
pub(all) suberror Failed {
  Failed(Problem)
}

///|
/// Agents branch on `code` and follow `next`. No text here may contain a secret.
pub fn Problem::explain(self : Problem) -> Map[String, Json] {
  let (code, retryable, next) = match self {
    NotLoggedIn =>
      (
        "not_logged_in", false, "ask the person to run `loomark login` in their own terminal",
      )
    NoToken =>
      (
        "no_token", false, "ask the person to run `loomark login` in their own terminal, or pipe a token to it",
      )
    NotAToken =>
      (
        "not_a_token", false, "copy the whole token, which starts with loomark_, and run `loomark login` again",
      )
    TypingNotHidden =>
      (
        "typing_not_hidden", false, "this terminal would show the token, so pipe it to `loomark login` instead",
      )
    InvalidToken(server) =>
      (
        "invalid_token",
        false,
        "the token expired or was revoked: ask the person to create one at \{server.value()} and run `loomark login`",
      )
    ServerUnavailable(server, ..) =>
      (
        "server_unavailable",
        true,
        "check the connection to \{server.value()}, then run the command again",
      )
    TimedOut => ("timed_out", true, "run the command again")
    UnexpectedReply(server, status~) =>
      (
        "unexpected_reply",
        false,
        "\{server.value()} answered \{status} and not as Loomark does: check the address, or update loomark",
      )
    NoCredentialsFolder =>
      (
        "no_credentials_folder", false, "set HOME, or XDG_CONFIG_HOME to an absolute path",
      )
    CredentialsUnreadable(path~) =>
      (
        "credentials_unreadable",
        false,
        "\{path} is damaged or cannot be read: ask the person to revoke its token in the browser and run `loomark login` again",
      )
    CredentialsNotChanged(folder~, ..) =>
      (
        "credentials_not_changed",
        false,
        "make sure that the folder \{folder} exists and may be written, then run the command again",
      )
  }
  let json : Map[String, Json] = {
    "code": Json(code),
    "retryable": Json(retryable),
    "next": Json(next),
  }
  if self
    is (ServerUnavailable(_, detail~) | CredentialsNotChanged(detail~, ..)) {
    json["detail"] = Json(detail)
  }
  json
}
