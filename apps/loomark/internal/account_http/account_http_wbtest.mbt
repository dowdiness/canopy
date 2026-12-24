///|
test "authorization response decoding returns validated URLs or unavailable" {
  assert_true(
    parse_authorization_url(
      "{\"url\":\"https://accounts.google.com/o/oauth2/auth?client=ok\"}",
    )
    is Some(_),
  )
  assert_true(parse_authorization_url("{}") is None)
  assert_true(parse_authorization_url("not JSON") is None)
}

///|
test "Google authorization URL parser validates HTTPS origin" {
  assert_true(
    GoogleAuthorizationUrl::parse(
      "https://accounts.google.com/o/oauth2/auth?client=ok",
    )
    is Some(_),
  )
  assert_true(
    GoogleAuthorizationUrl::parse("https://ACCOUNTS.GOOGLE.COM/oauth2/auth")
    is Some(_),
  )
  assert_true(
    GoogleAuthorizationUrl::parse("http://accounts.google.com/") is None,
  )
}

///|
test "Google authorization URL parser rejects hostile lookalike origins" {
  assert_true(
    GoogleAuthorizationUrl::parse("https://accounts.google.com:443/") is None,
  )
  assert_true(
    GoogleAuthorizationUrl::parse("https://accounts.google.com.evil.test/path")
    is None,
  )
  assert_true(
    GoogleAuthorizationUrl::parse("https://user@accounts.google.com/path")
    is None,
  )
  assert_true(
    GoogleAuthorizationUrl::parse("//accounts.google.com/path") is None,
  )
}

///|
test "token answers are read completely or not at all" {
  let token : Json = {
    "id": "t",
    "name": "laptop",
    "scope": "read_write",
    "createdAt": 1,
    "expiresAt": 2,
    "lastUsedAt": null,
  }
  let read : CliToken = {
    id: "t",
    name: "laptop",
    scope: ReadWrite,
    created_at: 1.0,
    expires_at: 2.0,
    last_used_at: None,
  }
  assert_eq(decode_tokens({ "tokens": [token] }), Some([read]))
  assert_eq(decode_tokens({ "tokens": [token, { "id": "u" }] }), None)
  assert_true(
    decode_issued({ "token": token, "secret": "s" })
    is Some({ secret: "s", .. }),
  )
  assert_true(decode_issued({ "token": token }) is None)
}

///|
test "a refusal is told apart by its code" {
  let refusal = (status : Int32, code : String) => {
    failure(status, @protocol.encode_error_code(code).stringify())
  }
  assert_eq(refusal(401, "sign_in_required"), AccountChanged)
  assert_eq(refusal(409, "account_changed"), AccountChanged)
  assert_eq(refusal(409, "token_limit_reached"), LimitReached)
  assert_eq(refusal(400, "invalid_request"), InvalidChoices)
  assert_eq(refusal(404, "not_found"), NotFound)
  assert_eq(refusal(503, "account_unavailable"), Unconfirmed)
  assert_eq(failure(502, "<html>"), Unconfirmed)
}
