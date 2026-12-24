///|
let account : Account = {
  id: @protocol.AccountId::parse("u") catch {
    _ => abort("fixture")
  },
  name: "U",
}

///|
fn token(scope : Scope) -> CliToken {
  {
    id: "t",
    name: "laptop",
    scope,
    created_at: Instant(0.0),
    expires_at: Instant(100.0),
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
    (
      ChangeCliTokens(Revoke(id="t")),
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
fn identified(
  authorization : String?,
  signed_in : Account?,
  matching_token : (Account, CliToken)?,
  now : Double,
) -> String {
  try {
    match
      Caller::identify(
        Credential::shown_in(authorization),
        signed_in~,
        matching_token~,
        now=Instant(now),
      ) {
      SignedIn(_) => "signed in"
      TokenHolder(_, _) => "token holder"
    }
  } catch {
    Refused(refusal) => refusal.status_and_code().1
  }
}

///|
test "a shown credential is never replaced by the sign-in" {
  let bearer = "Bearer loomark_" + "a".repeat(64)
  let known = Some((account, token(Read)))
  assert_eq(identified(None, Some(account), None, 0.0), "signed in")
  assert_eq(identified(None, None, known, 0.0), "sign_in_required")
  assert_eq(identified(Some(bearer), Some(account), None, 0.0), "invalid_token")
  assert_eq(
    identified(Some(bearer), Some(account), known, 99.0),
    "token holder",
  )
  assert_eq(
    identified(Some(bearer), Some(account), known, 100.0),
    "invalid_token",
  )
  for
    header in [
      "",
      "Bearer",
      "Basic dTpw",
      bearer + "a",
      bearer + ", " + bearer,
      "Bearer  loomark_" + "a".repeat(64),
      "Bearer loomark_" + "a".repeat(63),
      "Bearer loomark_" + "A".repeat(64),
      " " + bearer,
      bearer + "\n",
    ] {
    assert_eq(
      identified(Some(header), Some(account), known, 0.0),
      "invalid_token",
    )
  }
  assert_eq(
    identified(Some("bEARER loomark_" + "a".repeat(64)), None, known, 0.0),
    "token holder",
  )
}

///|
test "last use is recorded at most hourly" {
  let at = last => { ..token(Read), last_used_at: last, }
  assert_true(at(None).last_use_is_stale(now=Instant(0.0)))
  assert_false(
    at(Some(Instant(1.0))).last_use_is_stale(now=Instant(3_600_000.0)),
  )
  assert_true(
    at(Some(Instant(1.0))).last_use_is_stale(now=Instant(3_600_001.0)),
  )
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
      ("POST", "/api/account"),
      ("PUT", "/api/documents"),
      ("POST", "/api/documents/\{id}"),
      ("HEAD", "/api/documents/\{id}"),
      ("DELETE", "/api/cli-tokens"),
      ("GET", "/api/cli-tokens/t"),
    ] {
    assert_eq(requested(request.0, request.1), Err(MethodNotAllowed))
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
}

///|
/// Clients branch on these codes, so changing one breaks installed clients.
test "each refusal keeps its status and code" {
  let answers : Array[(Refusal, Int32, String)] = [
    (NotFound, 404, "not_found"),
    (MethodNotAllowed, 405, "method_not_allowed"),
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
