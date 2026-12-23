///|
test "parse_args handles help, version, and unknown commands" {
  assert_eq(parse_args([]), Ok(Help))
  assert_eq(parse_args(["--help"]), Ok(Help))
  assert_eq(parse_args(["-h"]), Ok(Help))
  assert_eq(parse_args(["read", "--help"]), Ok(Help))
  assert_eq(parse_args(["--version"]), Ok(Version))
  assert_eq(parse_args(["-V"]), Ok(Version))
  assert_true(parse_args(["bogus"]) is Err(_))
}

///|
test "parse_args parses read command variants and validates --raw" {
  assert_eq(
    parse_args(["read", "doc.md"]),
    Ok(
      Read(
        input=File("doc.md"),
        scopes=ReadOnlyArray::from_array([]),
        raw=false,
        format=Json,
      ),
    ),
  )
  assert_eq(
    parse_args([
      "read", "-", "--scope", "doc", "--scope=abc123def456", "--format=text",
    ]),
    Ok(
      Read(
        input=Stdin,
        scopes=ReadOnlyArray::from_array([
          @ops.ScopeId("doc"),
          @ops.ScopeId("abc123def456"),
        ]),
        raw=false,
        format=Text,
      ),
    ),
  )
  assert_eq(
    parse_args(["read", "doc.md", "--scope", "doc", "--raw"]),
    Ok(
      Read(
        input=File("doc.md"),
        scopes=ReadOnlyArray::from_array([@ops.ScopeId("doc")]),
        raw=true,
        format=Json,
      ),
    ),
  )
  assert_true(
    parse_args(["read", "doc.md", "--scope", "a", "--scope", "b", "--raw"])
    is Err(_),
  )
  assert_true(parse_args(["read"]) is Err(_))
}

///|
test "parse_args parses edit command variants and rejects collisions" {
  assert_eq(
    parse_args([
      "edit", "doc.md", "-j", "{\"expected_hash\":\"h\",\"scope\":\"doc\",\"content\":\"x\"}",
      "--dry-run", "--intent", "update",
    ]),
    Ok(
      Edit(
        input=File("doc.md"),
        spec=Inline("{\"expected_hash\":\"h\",\"scope\":\"doc\",\"content\":\"x\"}"),
        dry_run=true,
        intent=Some("update"),
        format=Json,
      ),
    ),
  )
  assert_eq(
    parse_args(["edit", "doc.md", "--spec", "-"]),
    Ok(
      Edit(
        input=File("doc.md"),
        spec=SpecSource::Stdin,
        dry_run=false,
        intent=None,
        format=Json,
      ),
    ),
  )
  assert_true(parse_args(["edit", "-", "--spec", "-"]) is Err(_))
  assert_true(
    parse_args(["edit", "doc.md", "--spec", "s.json", "-j", "{}"]) is Err(_),
  )
  assert_true(parse_args(["edit", "doc.md"]) is Err(_))
}
