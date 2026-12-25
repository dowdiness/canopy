///|
fn parse_spec_err(raw : String) -> String? {
  try {
    ignore(parse_edit_spec(raw))
    None
  } catch {
    @args.CliError(msg) => Some(msg)
  }
}

///|
test "parse_edit_spec parses replace and replace_exact specs" {
  let r1 = parse_edit_spec(
    "{\"expected_hash\":\"abc\",\"scope\":\"doc\",\"content\":\"# Hi\"}",
  )
  assert_eq(r1.expected_hash.as_str(), "abc")
  assert_eq(
    r1.op,
    @ops.EditOp::Replace(scope=@ops.ScopeId::doc(), content="# Hi"),
  )
  let r2 = parse_edit_spec(
    "{\"expected_hash\":\"abc\",\"scope\":\"s1\",\"old\":\"a\",\"new\":\"b\"}",
  )
  assert_eq(
    r2.op,
    @ops.EditOp::ReplaceExact(
      scope=@ops.ScopeId::parse("s1").unwrap(),
      old=@ops.MatchPattern::parse("a").unwrap(),
      new="b",
    ),
  )
}

///|
test "parse_edit_spec rejects unknown fields, empty invariants, and invalid shapes" {
  assert_eq(
    parse_spec_err(
      "{\"expected_hash\":\"abc\",\"scope\":\"doc\",\"content\":\"x\",\"dry_run\":true}",
    ),
    Some("unknown field \"dry_run\" in edit spec"),
  )
  assert_eq(
    parse_spec_err(
      "{\"expected_hash\":\"\",\"scope\":\"doc\",\"content\":\"x\"}",
    ),
    Some("edit spec field \"expected_hash\" must be a non-empty string"),
  )
  assert_eq(
    parse_spec_err(
      "{\"expected_hash\":\"abc\",\"scope\":\"\",\"content\":\"x\"}",
    ),
    Some("edit spec field \"scope\" must be a non-empty string"),
  )
  assert_eq(
    parse_spec_err(
      "{\"expected_hash\":\"abc\",\"scope\":\"doc\",\"old\":\"\",\"new\":\"b\"}",
    ),
    Some("edit spec field \"old\" must be a non-empty string"),
  )
  assert_eq(
    parse_spec_err(
      "{\"expected_hash\":\"abc\",\"scope\":\"doc\",\"content\":\"x\",\"old\":\"a\"}",
    ),
    Some("edit spec cannot combine \"content\" with \"old\"/\"new\""),
  )
  assert_eq(parse_spec_err("[]"), Some("edit spec must be a JSON object"))
  assert_true(
    parse_spec_err(
      "{\"expected_hash\":\"a\",\"expected_hash\":\"b\",\"scope\":\"doc\",\"content\":\"x\"}",
    )
    is Some(_),
  )
}

///|
test "a document is described with or without the text of its scopes" {
  let snapshot = @ops.Snapshot::parse("## Title\n\nBody\n")
  assert_eq(
    document_to_json(snapshot, [
      scope_to_json(snapshot.scope(@ops.ScopeId::doc()).unwrap()),
    ]),
    {
      "status": "ok",
      "source_hash": Json(snapshot.source_hash().as_str()),
      "scopes": [{ "id": "doc", "kind": "document", "lines": [1, 3] }],
      "diagnostics": [],
    },
  )
  let section = snapshot.scopes()[1]
  assert_eq(scope_to_json(section, content="Body"), {
    "id": Json(section.id.as_str()),
    "kind": "section",
    "depth": 2,
    "title": "Title",
    "lines": [1, 3],
    "content": "Body",
  })
}

///|
fn refused(
  text : String,
  op : @ops.EditOp,
  expected_hash? : String,
) -> Map[String, Json] raise {
  let snapshot = @ops.Snapshot::parse(text)
  let expected_hash = expected_hash.unwrap_or(snapshot.source_hash().as_str())
  try
    snapshot.apply_edit({
      expected_hash: @ops.SourceHash::parse(expected_hash).unwrap(),
      op,
    })
  catch {
    refusal => explain_refusal(refusal)
  } noraise {
    _ => fail("accepted")
  }
}

///|
test "every refusal has a code, a next step and its facts" {
  let doc = @ops.ScopeId::doc()
  let find = (scope, old) => {
    @ops.ReplaceExact(
      scope~,
      old=@ops.MatchPattern::parse(old).unwrap(),
      new="x",
    )
  }
  let preamble = @ops.Snapshot::parse("Hi\n\n# A\n").scopes()[1].id
  let rows : Array[(Map[String, Json], String, String)] = [
    (
      refused("a", Replace(scope=doc, content="b"), expected_hash="old"),
      "stale_source",
      "actual_hash",
    ),
    (
      refused("a", find(@ops.ScopeId::parse("none").unwrap(), "a")),
      "unknown_scope",
      "scope",
    ),
    (refused("a", find(doc, "b")), "no_match", "scope"),
    (refused("a\n\na", find(doc, "a")), "multiple_matches", "lines"),
    (
      refused("Hi\n\n# A\n", Replace(scope=preamble, content="# B\n\nHi")),
      "outer_structure_changed",
      "line",
    ),
    (
      refused("a", Replace(scope=doc, content="```\nx")),
      "new_diagnostics",
      "diagnostics",
    ),
    (
      try @ops.decode_utf8(b"\xff") catch {
        refusal => explain_refusal(refusal)
      } noraise {
        _ => fail("accepted")
      },
      "invalid_encoding",
      "detail",
    ),
  ]
  for row in rows {
    let (explanation, code, fact) = row
    assert_eq(explanation.get("code"), Some(Json(code)))
    assert_eq(explanation.get("retryable"), Some(false))
    assert_true(explanation.get("next") is Some(String(next)) && next != "")
    assert_true(explanation.contains(fact))
  }
}
