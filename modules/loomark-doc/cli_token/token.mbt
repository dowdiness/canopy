///|
/// Milliseconds since the epoch on the server's clock.
#derive(Eq, Compare, Debug)
pub struct Instant(Double)

///|
/// `None` for a number that is not a whole, non-negative millisecond held
/// exactly.
pub fn Instant::parse(milliseconds : Double) -> Instant? {
  guard milliseconds >= 0.0 &&
    milliseconds <= 9_007_199_254_740_991.0 &&
    @double.floor(milliseconds) == milliseconds else {
    return None
  }
  Some(Instant(milliseconds))
}

///|
pub fn Instant::days_later(self : Instant, days : Int32) -> Instant {
  Instant(self.0 + days.to_double() * 86_400_000.0)
}

///|
pub fn Instant::value(self : Instant) -> Double {
  self.0
}

///|
#derive(Eq, Debug)
pub(all) enum Scope {
  Read
  ReadWrite
}

///|
pub fn Scope::parse(name : String) -> Scope? {
  match name {
    "read" => Some(Read)
    "read_write" => Some(ReadWrite)
    _ => None
  }
}

///|
pub fn Scope::name(self : Scope) -> String {
  match self {
    Read => "read"
    ReadWrite => "read_write"
  }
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
#derive(Eq)
pub struct Secret {
  priv text : String
}

///|
pub fn Secret::parse(text : String) -> Secret? {
  if text =~ re"^loomark_[0-9a-f]{64}$" {
    Some({ text, })
  } else {
    None
  }
}

///|
/// A new secret. The bytes must be random and exactly 32.
pub fn Secret::from_random(bytes : Bytes) -> Secret {
  guard Secret::parse("loomark_" + @hex.encode(bytes)) is Some(secret) else {
    abort("a secret needs 32 random bytes")
  }
  secret
}

///|
/// Hand over the text itself: to its owner, or to whoever checks it.
pub fn Secret::reveal(self : Secret) -> String {
  self.text
}

///|
/// A new token with the secret that is shown only once.
#derive(Eq)
pub(all) struct IssuedToken {
  token : CliToken
  secret : Secret
}

///|
/// What a person chooses when creating a token.
#derive(Eq, Debug)
pub struct TokenRequest {
  name : String
  scope : Scope
  expires_in_days : Int32
}

///|
pub const MAX_NAME_CHARS : Int32 = 64

///|
/// `None` unless the name is neither empty nor too long, has no control
/// characters, and the token expires within a year.
pub fn TokenRequest::choose(
  name~ : String,
  scope~ : Scope,
  expires_in_days~ : Int32,
) -> TokenRequest? {
  let name = name.trim().to_owned()
  guard name.char_length() is (1..<=MAX_NAME_CHARS) &&
    !name.iter().any(c => c.is_control()) &&
    expires_in_days is (1..<=365) else {
    return None
  }
  Some({ name, scope, expires_in_days, })
}
