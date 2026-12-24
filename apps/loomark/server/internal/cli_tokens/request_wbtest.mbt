///|
test "a token request is exact and bounded" {
  let request = (name : String, scope : String, days : Json) => {
    TokenRequest::read({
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
  for days in ([0, 366, 1.5, -1, "1", null] : Array[Json]) {
    assert_false(request("a", "read", days))
  }
  assert_false(request("a", "admin", 1))
  assert_false(TokenRequest::read({ "name": "a", "scope": "read" }) is Some(_))
  assert_false(
    TokenRequest::read({
      "name": "a",
      "scope": "read",
      "expiresInDays": 1,
      "owner": "v",
    })
    is Some(_),
  )
}
