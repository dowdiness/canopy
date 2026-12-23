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
