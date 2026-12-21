///|
test "parse_authorization_url accepts Google HTTPS URLs only" {
  let ok = parse_authorization_url(
    "{\"url\":\"https://accounts.google.com/o/oauth2/v2/auth?x=1\"}",
  )
  assert_true(ok is Some(_))
  let bad = parse_authorization_url("{\"url\":\"https://evil.example/auth\"}")
  assert_true(bad is None)
}
