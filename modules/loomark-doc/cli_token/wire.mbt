///|
/// The JSON that `/api/cli-tokens` and `/api/account` exchange.
pub fn CliToken::encode(self : CliToken) -> Json {
  {
    "id": Json(self.id),
    "name": Json(self.name),
    "scope": Json(self.scope.name()),
    "createdAt": Json(self.created_at.0),
    "expiresAt": Json(self.expires_at.0),
    "lastUsedAt": self.last_used_at.map_or(Json::null(), at => Json(at.0)),
  }
}

///|
pub fn CliToken::decode(json : Json) -> CliToken? {
  guard json
    is {
      "id": String(id),
      "name": String(name),
      "scope": String(scope),
      "createdAt": Number(created_at, ..),
      "expiresAt": Number(expires_at, ..),
      "lastUsedAt": last_used_at,
      ..
    } &&
    Scope::parse(scope) is Some(scope) &&
    Instant::parse(created_at) is Some(created_at) &&
    Instant::parse(expires_at) is Some(expires_at) else {
    return None
  }
  let last_used_at = match last_used_at {
    Null => None
    Number(at, ..) if Instant::parse(at) is Some(at) => Some(at)
    _ => return None
  }
  Some({ id, name, scope, created_at, expires_at, last_used_at, })
}

///|
pub fn encode_tokens(tokens : Array[CliToken]) -> Json {
  { "tokens": Json(tokens.map(token => token.encode())) }
}

///|
/// All the tokens, or `None` if any of them is unreadable.
pub fn decode_tokens(json : Json) -> Array[CliToken]? {
  guard json is { "tokens": Array(items), .. } else { return None }
  let tokens = items.filter_map(CliToken::decode)
  if tokens.length() == items.length() {
    Some(tokens)
  } else {
    None
  }
}

///|
pub fn IssuedToken::encode(self : IssuedToken) -> Json {
  { "secret": Json(self.secret.text), "token": self.token.encode() }
}

///|
pub fn IssuedToken::decode(json : Json) -> IssuedToken? {
  guard json is { "secret": String(secret), "token": token, .. } &&
    Secret::parse(secret) is Some(secret) &&
    CliToken::decode(token) is Some(token) else {
    return None
  }
  Some({ token, secret, })
}

///|
pub fn TokenRequest::encode(self : TokenRequest) -> Json {
  {
    "name": Json(self.name),
    "scope": Json(self.scope.name()),
    "expiresInDays": Json(self.expires_in_days),
  }
}

///|
/// Exactly the three choices: an unknown field is a request we do not understand.
pub fn TokenRequest::decode(json : Json) -> TokenRequest? {
  guard json is Object(fields) &&
    fields.length() == 3 &&
    fields
    is {
      "name": String(name),
      "scope": String(scope),
      "expiresInDays": Number(days, ..),
      ..
    } &&
    Scope::parse(scope) is Some(scope) &&
    days.to_int().to_double() == days else {
    return None
  }
  TokenRequest::choose(name~, scope~, expires_in_days=days.to_int())
}
