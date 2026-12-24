///|
/// One account's CLI tokens. Holding this value is what limits every query to
/// that account. A row that has not expired is a usable token; revoking a token
/// deletes its row.
pub struct AccountTokens {
  priv db : @d1.Database
  priv owner : @d1.Value
}

///|
pub fn AccountTokens::AccountTokens(
  db : @d1.Database,
  account : @protocol.AccountId,
) -> AccountTokens {
  { db, owner: Text(account.value()), }
}

///|
const MAX_TOKENS_PER_ACCOUNT : Double = 10.0

///|
const ONE_DAY_IN_MS : Double = 86_400_000.0

///|
const ONE_HOUR_IN_MS : Double = 3_600_000.0

///|
/// Newest first.
pub async fn AccountTokens::usable(
  self : AccountTokens,
  now~ : @cli_token.Instant,
) -> Array[@cli_token.CliToken] {
  self.db
  .prepare(
    (
      #|SELECT id, name, scope, created_at, expires_at, last_used_at
      #|FROM cli_tokens WHERE owner = ?1 ORDER BY created_at DESC, id
    ),
    [self.owner],
  )
  .all()
  .map(read_token)
  .filter(token => token.is_usable(at=now))
}

///|
/// `None` if the account already has all the tokens it may have. Expired ones
/// are cleared first, so they never use up the allowance.
pub async fn AccountTokens::create(
  self : AccountTokens,
  request : @cli_token.TokenRequest,
  now~ : @cli_token.Instant,
) -> @cli_token.IssuedToken? {
  let expires_at = now.value() +
    request.expires_in_days.to_double() * ONE_DAY_IN_MS
  guard @cli_token.Secret::parse("loomark_\{random_hex(bytes=32)}")
    is Some(secret) &&
    @cli_token.Instant::parse(expires_at) is Some(expires_at) else {
    fail("this host cannot issue a token")
  }
  let token : @cli_token.CliToken = {
    id: random_hex(bytes=16),
    name: request.name,
    scope: request.scope,
    created_at: now,
    expires_at,
    last_used_at: None,
  }
  let clear_expired = self.db.prepare(
    "DELETE FROM cli_tokens WHERE owner = ?1 AND expires_at <= ?2",
    [self.owner, Number(now.value())],
  )
  let add_if_allowed = self.db.prepare(
    (
      #|INSERT INTO cli_tokens (owner, id, token_hash, name, scope, created_at, expires_at)
      #|SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7
      #|WHERE (SELECT count(*) FROM cli_tokens WHERE owner = ?1) < ?8
      #|RETURNING id
    ),
    [
      self.owner,
      Text(token.id),
      Text(fingerprint(secret)),
      Text(token.name),
      Text(token.scope.name()),
      Number(token.created_at.value()),
      Number(token.expires_at.value()),
      Number(MAX_TOKENS_PER_ACCOUNT),
    ],
  )
  match self.db.batch([clear_expired, add_if_allowed]) {
    [_, [_]] => Some({ token, secret, })
    [_, []] => None
    _ => raise @d1.InvalidResult
  }
}

///|
/// Whether there was such a token.
pub async fn AccountTokens::revoke(self : AccountTokens, id~ : String) -> Bool {
  let revoked = self.db
    .prepare(
      "DELETE FROM cli_tokens WHERE owner = ?1 AND id = ?2 RETURNING id",
      [self.owner, Text(id)],
    )
    .all()
  revoked is [_]
}

///|
/// The last use is shown to people choosing which token to revoke, so an hour
/// is precise enough and most requests write nothing. The update never moves
/// the time backwards, however late it runs. Losing it changes nothing the
/// token may do, so a failure does not fail the request it accompanies.
pub async fn AccountTokens::record_use(
  self : AccountTokens,
  token : @cli_token.CliToken,
  now~ : @cli_token.Instant,
) -> Unit noraise {
  if token.last_used_at is Some(at) && now.value() - at.value() < ONE_HOUR_IN_MS {
    return
  }
  try {
    let _ = self.db
      .prepare(
        (
          #|UPDATE cli_tokens SET last_used_at = max(ifnull(last_used_at, 0), ?3)
          #|WHERE owner = ?1 AND id = ?2
        ),
        [self.owner, Text(token.id), Number(now.value())],
      )
      .all()
  } catch {
    _ => ()
  }
}

///|
fn random_hex(bytes~ : Int32) -> String raise {
  guard @env.rand(bytes) is Some(random) else {
    fail("this host has no secure random source")
  }
  @hex.encode(random)
}
