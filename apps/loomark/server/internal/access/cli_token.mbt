///|
/// Milliseconds since the epoch on the server's clock.
#derive(Eq, Compare, Debug)
pub(all) struct Instant(Double)

///|
/// `None` for a number that is not a whole millisecond this server could write.
pub fn Instant::from_stored(milliseconds : Double) -> Instant? {
  let changed_at = @protocol.ChangeTime::parse(milliseconds) catch {
    _ => return None
  }
  Some(Instant(changed_at.value()))
}

///|
pub fn Instant::days_later(self : Instant, days : Int32) -> Instant {
  Instant(self.0 + days.to_double() * 86_400_000.0)
}

///|
#derive(Eq, Debug)
pub(all) enum Scope {
  Read
  ReadWrite
}

///|
/// Everything about a CLI token except its secret.
#derive(Eq, Debug)
pub(all) struct CliToken {
  id : String
  name : String
  scope : Scope
  created_at : Instant
  expires_at : Instant
  last_used_at : Instant?
}

///|
pub fn CliToken::is_usable(self : CliToken, at~ : Instant) -> Bool {
  at < self.expires_at
}

///|
/// The text the CLI holds. It has no Debug or ToJson, so it cannot be logged
/// or serialized by accident.
pub struct TokenSecret {
  priv text : String
}

///|
pub fn TokenSecret::from_random(bytes_in_hex : String) -> TokenSecret {
  { text: "loomark_\{bytes_in_hex}", }
}

///|
/// Hand the text to its owner, once, when the token is issued.
pub fn TokenSecret::reveal(self : TokenSecret) -> String {
  self.text
}

///|
/// What the Authorization header shows us.
pub enum Credential {
  NoCredential
  CliTokenSecret(TokenSecret)
  Unrecognized
}

///|
pub fn Credential::shown_in(authorization : String?) -> Credential {
  match authorization {
    None => NoCredential
    Some(header) =>
      if header =~ (
          re"^(?i:bearer) " +
          (re"loomark_[0-9a-f]{64}" as secret) +
          re"$"
        ) {
        CliTokenSecret({ text: secret.to_owned(), })
      } else {
        Unrecognized
      }
  }
}

///|
const ONE_HOUR_IN_MS : Double = 3_600_000.0

///|
/// The last use is shown to people choosing which token to revoke, so an hour
/// is precise enough and most requests write nothing.
pub fn CliToken::last_use_is_stale(self : CliToken, now~ : Instant) -> Bool {
  match self.last_used_at {
    None => true
    Some(last_used_at) => now.0 - last_used_at.0 >= ONE_HOUR_IN_MS
  }
}
