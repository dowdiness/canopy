///|
/// What the Authorization header shows us.
pub enum Credential {
  NoCredential
  CliTokenSecret(@cli_token.Secret)
  Unrecognized
}

///|
/// The header alone decides which credential counts. One that is present but
/// unusable is `Unrecognized`, never `NoCredential`.
pub fn Credential::shown_in(authorization : String?) -> Credential {
  match authorization {
    None => NoCredential
    Some(header) =>
      if header =~ (re"^(?i:bearer) ", after=text) &&
        @cli_token.Secret::parse(text.to_owned()) is Some(secret) {
        CliTokenSecret(secret)
      } else {
        Unrecognized
      }
  }
}
