///|
/// The CLI tokens that have been created. A row that has not expired is a
/// usable token; revoking a token deletes its row.
pub struct CliTokens {
  priv db : @d1.Database
}

///|
pub fn CliTokens::CliTokens(db : @d1.Database) -> CliTokens {
  { db, }
}

///|
/// D1 returned something this server never writes.
pub(all) suberror UnreadableRow {
  UnreadableRow
}

///|
pub enum Creation {
  Created(@access.CliToken, @access.TokenSecret)
  LimitReached
}

///|
const MAX_TOKENS_PER_ACCOUNT : Double = 10.0

///|
pub async fn CliTokens::find(
  self : CliTokens,
  secret : @access.TokenSecret,
) -> (@access.Account, @access.CliToken)? {
  let row = self.db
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
    raise UnreadableRow
  }
  Some(({ id: @protocol.AccountId::parse(id), name, }, read_token(row)))
}

///|
pub async fn CliTokens::usable_by(
  self : CliTokens,
  owner : @access.Account,
  now~ : @access.Instant,
) -> Array[@access.CliToken] {
  self.db
  .prepare(
    (
      #|SELECT id, name, scope, created_at, expires_at, last_used_at
      #|FROM cli_tokens WHERE owner = ?1 ORDER BY created_at DESC, id
    ),
    [Text(owner.id.value())],
  )
  .all()
  .map(read_token)
  .filter(token => token.is_usable(at=now))
}

///|
/// Expired tokens are cleared first, so they never use up the allowance.
pub async fn CliTokens::create(
  self : CliTokens,
  owner : @access.Account,
  request : TokenRequest,
  now~ : @access.Instant,
) -> Creation {
  let secret = @access.TokenSecret::from_random(random_hex(bytes=32))
  let token : @access.CliToken = {
    id: random_hex(bytes=16),
    name: request.name,
    scope: request.scope,
    created_at: now,
    expires_at: now.days_later(request.expires_in_days),
    last_used_at: None,
  }
  let clear_expired = self.db.prepare(
    "DELETE FROM cli_tokens WHERE owner = ?1 AND expires_at <= ?2",
    [Text(owner.id.value()), Number(now.0)],
  )
  let add_if_allowed = self.db.prepare(
    (
      #|INSERT INTO cli_tokens (owner, id, token_hash, name, scope, created_at, expires_at)
      #|SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7
      #|WHERE (SELECT count(*) FROM cli_tokens WHERE owner = ?1) < ?8
      #|RETURNING id
    ),
    [
      Text(owner.id.value()),
      Text(token.id),
      Text(fingerprint(secret)),
      Text(token.name),
      Text(scope_name(token.scope)),
      Number(token.created_at.0),
      Number(token.expires_at.0),
      Number(MAX_TOKENS_PER_ACCOUNT),
    ],
  )
  match self.db.batch([clear_expired, add_if_allowed]) {
    [_, [_]] => Created(token, secret)
    [_, []] => LimitReached
    _ => raise UnreadableRow
  }
}

///|
pub async fn CliTokens::revoke(
  self : CliTokens,
  owner : @access.Account,
  id~ : String,
) -> Bool {
  let revoked = self.db
    .prepare(
      "DELETE FROM cli_tokens WHERE owner = ?1 AND id = ?2 RETURNING id",
      [Text(owner.id.value()), Text(id)],
    )
    .all()
  revoked is [_]
}

///|
/// Keep the time of last use to the hour. The row is checked again in the
/// update, so a slow request cannot move the time backwards. Losing this record
/// changes nothing the token may do, so a failure is ignored instead of failing
/// the request it accompanies.
pub async fn CliTokens::record_use(
  self : CliTokens,
  owner : @access.Account,
  token : @access.CliToken,
  now~ : @access.Instant,
) -> Unit noraise {
  guard token.last_use_is_stale(now~) else { return }
  try {
    let _ = self.db
      .prepare(
        (
          #|UPDATE cli_tokens SET last_used_at = ?3
          #|WHERE owner = ?1 AND id = ?2
          #|  AND (last_used_at IS NULL OR last_used_at <= ?3 - 3600000)
        ),
        [Text(owner.id.value()), Text(token.id), Number(now.0)],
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

///|
async fn fingerprint(secret : @access.TokenSecret) -> String {
  @crypto.sha256(secret.reveal())
}

///|
fn read_token(row : Json) -> @access.CliToken raise UnreadableRow {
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
    read_scope(scope) is Some(scope) &&
    @access.Instant::from_stored(created_at) is Some(created_at) &&
    @access.Instant::from_stored(expires_at) is Some(expires_at) else {
    raise UnreadableRow
  }
  let last_used_at : @access.Instant? = match last_used_at {
    Null => None
    Number(at, ..) if @access.Instant::from_stored(at) is Some(at) => Some(at)
    _ => raise UnreadableRow
  }
  { id, name, scope, created_at, expires_at, last_used_at, }
}
