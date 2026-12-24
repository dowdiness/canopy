///|
/// Whose token this is, if it still works. The secret alone finds the row, so
/// this is the one query that no account limits.
pub async fn find_usable(
  db : @d1.Database,
  secret : @cli_token.Secret,
  now~ : @cli_token.Instant,
) -> (@access.Account, @cli_token.CliToken)? {
  let row = db
    .prepare(
      (
        #|SELECT owner, user.name AS owner_name, cli_tokens.id, cli_tokens.name, scope,
        #|  created_at, expires_at, last_used_at
        #|FROM cli_tokens JOIN user ON user.id = owner
        #|WHERE token_hash = ?1
      ),
      [Text(fingerprint(secret))],
    )
    .first()
  guard row is Some(row) else { return None }
  guard row is { "owner": String(id), "owner_name": String(name), .. } else {
    raise @d1.InvalidResult
  }
  let token = read_token(row)
  guard token.is_usable(at=now) else { return None }
  Some(({ id: @protocol.AccountId::parse(id), name, }, token))
}

///|
async fn fingerprint(secret : @cli_token.Secret) -> String {
  @crypto.sha256(secret.reveal())
}

///|
/// A row this server never writes is an error, not a token without an expiry.
fn read_token(row : Json) -> @cli_token.CliToken raise @d1.DatabaseError {
  guard row
    is {
      "id": String(id),
      "name": String(name),
      "scope": String(scope),
      "created_at": Number(created_at, ..),
      "expires_at": Number(expires_at, ..),
      "last_used_at": last_used_at,
      ..
    } &&
    @cli_token.Scope::parse(scope) is Some(scope) &&
    @cli_token.Instant::parse(created_at) is Some(created_at) &&
    @cli_token.Instant::parse(expires_at) is Some(expires_at) else {
    raise InvalidResult
  }
  let last_used_at = match last_used_at {
    Null => None
    Number(at, ..) if @cli_token.Instant::parse(at) is Some(at) => Some(at)
    _ => raise InvalidResult
  }
  { id, name, scope, created_at, expires_at, last_used_at, }
}
