///|
fn at(milliseconds : Double) -> @cli_token.Instant {
  @cli_token.Instant::parse(milliseconds).unwrap()
}

///|
fn token(last_used_at : @cli_token.Instant?) -> @cli_token.CliToken {
  {
    id: "t",
    name: "laptop",
    scope: ReadWrite,
    created_at: at(1.0),
    expires_at: at(100.0),
    last_used_at,
  }
}

///|
test "a token works until the moment it expires" {
  assert_true(token(None).is_usable(at=at(99.0)))
  assert_false(token(None).is_usable(at=at(100.0)))
}

///|
test "a time is a whole, exact, non-negative number" {
  assert_true(@cli_token.Instant::parse(0.0) is Some(_))
  for
    milliseconds in [
      -1.0, 1.5, 9_007_199_254_740_992.0, @double.not_a_number, @double.infinity,
    ] {
    assert_true(@cli_token.Instant::parse(milliseconds) is None)
  }
}

///|
test "a secret has exactly one form" {
  let hex = "0123456789abcdef".repeat(4)
  assert_true(@cli_token.Secret::parse("loomark_" + hex) is Some(_))
  assert_eq(
    @cli_token.Secret::from_random(Bytes::make(32, b'\xab')).reveal(),
    "loomark_" + "ab".repeat(32),
  )
  for
    text in [
      "",
      hex,
      "loomark_",
      "loomark_" + hex + "0",
      "loomark_" + "A".repeat(64),
      " loomark_" + hex,
      "loomark_" + hex + "\n",
    ] {
    assert_true(@cli_token.Secret::parse(text) is None)
  }
}

///|
test "a token request is exact and bounded" {
  let request = (name : String, scope : String, days : Json) => {
    @cli_token.TokenRequest::decode({
      "name": Json(name),
      "scope": Json(scope),
      "expiresInDays": days,
    })
    is Some(_)
  }
  assert_true(request("a", "read", 1))
  assert_true(request("  " + "界".repeat(64) + " ", "read_write", 365))
  for name in ["", "   ", "a".repeat(65), "a\u001bb", "a\nb"] {
    assert_false(request(name, "read", 1))
  }
  for days in ([0, 366, 1.5, -1, 4294967297, "1", null] : Array[Json]) {
    assert_false(request("a", "read", days))
  }
  assert_false(request("a", "admin", 1))
  let missing : Json = { "name": "a", "scope": "read" }
  let extra : Json = {
    "name": "a",
    "scope": "read",
    "expiresInDays": 1,
    "owner": "v",
  }
  assert_true(@cli_token.TokenRequest::decode(missing) is None)
  assert_true(@cli_token.TokenRequest::decode(extra) is None)
}

///|
/// Installed clients read this JSON, so its form is pinned, not only its
/// round trip.
test "the JSON of tokens is stable" {
  let json : Json = {
    "id": "t",
    "name": "laptop",
    "scope": "read_write",
    "createdAt": 1,
    "expiresAt": 100,
    "lastUsedAt": null,
  }
  assert_eq(token(None).encode(), json)
  let used = token(Some(at(2.0)))
  let tokens = [token(None), used]
  assert_eq(
    @cli_token.decode_tokens(@cli_token.encode_tokens(tokens)),
    Some(tokens),
  )
  assert_true(
    @cli_token.decode_tokens({ "tokens": [json, { "id": "u" }] }) is None,
  )
  let secret = "loomark_" + "0".repeat(64)
  let issued : Json = { "secret": Json(secret), "token": json }
  guard @cli_token.IssuedToken::decode(issued) is Some(read) else {
    fail("unreadable")
  }
  assert_eq(read.token, token(None))
  assert_eq(read.secret.reveal(), secret)
  assert_eq(read.encode(), issued)
  assert_true(
    @cli_token.IssuedToken::decode({ "secret": "s", "token": json }) is None,
  )
  let request : Json = { "name": "a", "scope": "read", "expiresInDays": 90 }
  assert_eq(
    @cli_token.TokenRequest::decode(request).map(request => request.encode()),
    Some(request),
  )
}
