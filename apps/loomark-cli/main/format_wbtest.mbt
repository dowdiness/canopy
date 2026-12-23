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
test "scope_to_json and refusal_to_json match wire contract" {
  let snap = @ops.Snapshot::parse("Intro\n\n## Title\n\nBody\n")
  let scopes_json = snap.scopes().iter().map(scope_to_json).collect()
  match scopes_json {
    [doc, preamble, section] => {
      json_inspect(doc, content={
        "id": "doc",
        "kind": "document",
        "lines": [1, 5],
      })
      match preamble {
        { "kind": "preamble", "lines": [1, 1], "id": String(id), .. } =>
          assert_eq(id.length(), 12)
        _ => fail("unexpected preamble json")
      }
      match section {
        {
          "kind": "section",
          "depth": 2,
          "title": "Title",
          "lines": [3, 5],
          "id": String(id),
          ..
        } => assert_eq(id.length(), 12)
        _ => fail("unexpected section json")
      }
    }
    _ => fail("expected 3 scopes")
  }
  let stale_json : Json? = try {
    ignore(
      snap.apply_edit({
        expected_hash: @ops.SourceHash::parse("wrong").unwrap(),
        op: Replace(scope=@ops.ScopeId::doc(), content="x"),
      }),
    )
    None
  } catch {
    refusal => Some(refusal_to_json(refusal))
  }
  match stale_json {
    Some(
      {
        "status": "refused",
        "code": "stale_source",
        "expected_hash": "wrong",
        "actual_hash": String(actual),
        ..
      },
    ) => assert_eq(actual, snap.source_hash().as_str())
    _ => fail("unexpected stale_source json")
  }
  let multi_snap = @ops.Snapshot::parse("dup\n\ndup\n")
  let multi_json : Json? = try {
    ignore(
      multi_snap.apply_edit({
        expected_hash: multi_snap.source_hash(),
        op: ReplaceExact(
          scope=@ops.ScopeId::doc(),
          old=@ops.MatchPattern::parse("dup").unwrap(),
          new="one",
        ),
      }),
    )
    None
  } catch {
    refusal => Some(refusal_to_json(refusal))
  }
  json_inspect(multi_json.unwrap(), content={
    "status": "refused",
    "code": "multiple_matches",
    "scope": "doc",
    "lines": [1, 3],
  })
}
