///|
let account : Account = {
  id: @protocol.AccountId::parse("u") catch {
    _ => abort("fixture")
  },
  name: "U",
}

///|
fn token(scope : @cli_token.Scope) -> @cli_token.CliToken {
  let now = @cli_token.Instant::parse(0.0).unwrap()
  {
    id: "t",
    name: "laptop",
    scope,
    created_at: now,
    expires_at: now,
    last_used_at: None,
  }
}

///|
fn verdict(
  caller : Caller,
  action : Action,
  from_same_origin~ : Bool,
  expected_account~ : String = "u",
) -> String {
  try {
    let _ = caller.authorize(
      action,
      expected_account=Some(expected_account),
      from_same_origin~,
    )
    "ok"
  } catch {
    Refused(refusal) => refusal.status_and_code().1
  }
}

///|
test "who may do what" {
  let document = @protocol.DocumentId::parse(
    "a2000000-0000-4000-8000-000000000001",
  )
  let rows : Array[(Action, Array[String])] = [
    (ShowAccount, ["ok", "ok", "ok", "ok"]),
    (ReadDocuments(List), ["ok", "ok", "ok", "ok"]),
    (ReadDocuments(Open(document)), ["ok", "ok", "ok", "ok"]),
    (
      ChangeDocument(document, Save),
      ["ok", "origin_not_allowed", "ok", "read_only_token"],
    ),
    (
      ChangeDocument(document, Delete),
      ["ok", "origin_not_allowed", "ok", "read_only_token"],
    ),
    (
      ListCliTokens,
      ["ok", "ok", "token_cannot_manage_tokens", "token_cannot_manage_tokens"],
    ),
    (
      ChangeCliTokens(Create),
      [
        "ok", "origin_not_allowed", "token_cannot_manage_tokens", "token_cannot_manage_tokens",
      ],
    ),
    (ChangeCliTokens(Revoke(id="t")), ["ok", "origin_not_allowed", "ok", "ok"]),
    (
      ChangeCliTokens(Revoke(id="another")),
      [
        "ok", "origin_not_allowed", "token_cannot_manage_tokens", "token_cannot_manage_tokens",
      ],
    ),
  ]
  for row in rows {
    let (action, expected) = row
    assert_eq(
      [
        verdict(SignedIn(account), action, from_same_origin=true),
        verdict(SignedIn(account), action, from_same_origin=false),
        verdict(
          TokenHolder(account, token(ReadWrite)),
          action,
          from_same_origin=false,
        ),
        verdict(
          TokenHolder(account, token(Read)),
          action,
          from_same_origin=true,
        ),
      ],
      expected,
    )
    let elsewhere = verdict(
      TokenHolder(account, token(Read)),
      action,
      from_same_origin=true,
      expected_account="v",
    )
    assert_eq(
      elsewhere,
      if action is ShowAccount {
        "ok"
      } else {
        "account_changed"
      },
    )
  }
}

///|
test "an Authorization header that is not exactly a token is never ignored" {
  let secret = "loomark_" + "a".repeat(64)
  assert_true(Credential::shown_in(None) is NoCredential)
  for header in ["Bearer " + secret, "bEARER " + secret] {
    assert_true(
      Credential::shown_in(Some(header)) is CliTokenSecret(shown) &&
      shown.reveal() == secret,
    )
  }
  let bearer = "Bearer " + secret
  for
    header in [
      "",
      "Bearer",
      "Basic dTpw",
      secret,
      bearer + "a",
      bearer + ", " + bearer,
      "Bearer  " + secret,
      "Bearer loomark_" + "a".repeat(63),
      "Bearer loomark_" + "A".repeat(64),
      " " + bearer,
      bearer + "\n",
    ] {
    assert_true(Credential::shown_in(Some(header)) is Unrecognized)
  }
}

///|
test "what each request asks for" {
  let id = "a2000000-0000-4000-8000-000000000001"
  let requested = (verb : String, path : String) => {
    Ok(Action::requested_by(verb~, path~)) catch {
      Refused(refusal) => Err(refusal)
    }
  }
  let document = @protocol.DocumentId::parse(id)
  for
    row in (
      [
        ("GET", "/api/account", ShowAccount),
        ("GET", "/api/documents", ReadDocuments(List)),
        ("GET", "/api/documents/\{id}", ReadDocuments(Open(document))),
        ("PUT", "/api/documents/\{id}", ChangeDocument(document, Save)),
        ("DELETE", "/api/documents/\{id}", ChangeDocument(document, Delete)),
        ("GET", "/api/cli-tokens", ListCliTokens),
        ("POST", "/api/cli-tokens", ChangeCliTokens(Create)),
        ("DELETE", "/api/cli-tokens/t", ChangeCliTokens(Revoke(id="t"))),
      ] : Array[(String, String, Action)]) {
    let (verb, path, action) = row
    assert_eq(requested(verb, path), Ok(action))
  }
  for
    request in [
      ("POST", "/api/account", "GET"),
      ("PUT", "/api/documents", "GET"),
      ("POST", "/api/documents/\{id}", "GET, PUT, DELETE"),
      ("HEAD", "/api/documents/\{id}", "GET, PUT, DELETE"),
      ("DELETE", "/api/cli-tokens", "GET, POST"),
      ("GET", "/api/cli-tokens/t", "DELETE"),
    ] {
    let (verb, path, allow) = request
    assert_eq(requested(verb, path), Err(MethodNotAllowed(allow~)))
  }
  for
    path in [
      "/api",
      "/api/",
      "/api/unknown",
      "/api/accounts",
      "/api/documents/",
      "/api/documents/x",
      "/api/documents/\{id}/x",
      "/other",
    ] {
    assert_eq(requested("GET", path), Err(NotFound))
  }
  // Answering that such a token is gone would hide a mistake in the address.
  for path in ["/api/cli-tokens/", "/api/cli-tokens/t/x"] {
    assert_eq(requested("DELETE", path), Err(NotFound))
  }
}

///|
/// Clients branch on these codes, so changing one breaks installed clients.
test "each refusal keeps its status and code" {
  let answers : Array[(Refusal, Int32, String)] = [
    (NotFound, 404, "not_found"),
    (MethodNotAllowed(allow="GET"), 405, "method_not_allowed"),
    (SignInRequired, 401, "sign_in_required"),
    (InvalidToken, 401, "invalid_token"),
    (AccountChanged, 409, "account_changed"),
    (ReadOnlyToken, 403, "read_only_token"),
    (TokenCannotManageTokens, 403, "token_cannot_manage_tokens"),
    (OriginNotAllowed, 403, "origin_not_allowed"),
    (TokenLimitReached, 409, "token_limit_reached"),
    (RevisionConflict, 409, "revision_conflict"),
    (OperationIdReused, 422, "operation_id_reused"),
    (InvalidCursor, 400, "invalid_cursor"),
    (InvalidRequest, 400, "invalid_request"),
    (JsonRequired, 415, "json_required"),
    (DocumentTooLarge, 413, "document_too_large"),
  ]
  for answer in answers {
    let (refusal, status, code) = answer
    assert_eq(refusal.status_and_code(), (status, code))
  }
}
