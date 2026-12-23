///|
fn parse_err(args : ArrayView[String]) -> Bool {
  try {
    ignore(parse_args(args))
    false
  } catch {
    CliError(_) => true
  }
}

///|
test "parse_args handles help, version, and unknown commands" {
  assert_eq(parse_args([]), Help)
  assert_eq(parse_args(["--help"]), Help)
  assert_eq(parse_args(["-h"]), Help)
  assert_eq(parse_args(["read", "--help"]), Help)
  assert_eq(parse_args(["--version"]), Version)
  assert_eq(parse_args(["-V"]), Version)
  assert_true(parse_err(["bogus"]))
}

///|
test "parse_args parses read command variants into Outline, Scopes, and Raw" {
  assert_eq(
    parse_args(["read", "doc.md"]),
    Read(Outline(input=File("doc.md"), format=Json)),
  )
  assert_eq(
    parse_args([
      "read", "-", "--scope", "doc", "--scope=abc123def456", "--format=text",
    ]),
    Read(
      Scopes(
        input=Stdin,
        scopes=ReadOnlyArray::from_array([
          @ops.ScopeId("doc"),
          @ops.ScopeId("abc123def456"),
        ]),
        format=Text,
      ),
    ),
  )
  assert_eq(
    parse_args(["read", "doc.md", "--raw"]),
    Read(Raw(input=File("doc.md"), scope=@ops.ScopeId("doc"))),
  )
  assert_eq(
    parse_args(["read", "doc.md", "--scope", "abc123", "--raw"]),
    Read(Raw(input=File("doc.md"), scope=@ops.ScopeId("abc123"))),
  )
  assert_true(parse_err(["read", "doc.md", "--raw", "--format", "json"]))
  assert_true(
    parse_err(["read", "doc.md", "--scope", "a", "--scope", "b", "--raw"]),
  )
  assert_true(parse_err(["read"]))
}

///|
test "parse_args parses edit command variants and rejects collisions" {
  assert_eq(
    parse_args([
      "edit", "doc.md", "-j", "{\"expected_hash\":\"h\",\"scope\":\"doc\",\"content\":\"x\"}",
      "--dry-run",
    ]),
    Edit(
      input=File("doc.md"),
      spec=Inline(
        "{\"expected_hash\":\"h\",\"scope\":\"doc\",\"content\":\"x\"}",
      ),
      dry_run=true,
      format=Json,
    ),
  )
  assert_eq(
    parse_args(["edit", "doc.md", "--spec", "-"]),
    Edit(
      input=File("doc.md"),
      spec=SpecSource::Stdin,
      dry_run=false,
      format=Json,
    ),
  )
  assert_true(parse_err(["edit", "-", "--spec", "-"]))
  assert_true(parse_err(["edit", "doc.md", "--spec", "s.json", "-j", "{}"]))
  assert_true(parse_err(["edit", "doc.md"]))
}
