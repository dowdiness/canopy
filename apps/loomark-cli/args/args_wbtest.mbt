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

///|
test "extract_mod_version parses moon.mod version and ignores non-matching keys" {
  assert_eq(
    extract_mod_version("name = \"x\"\nversion = \"1.2.3\"\n"),
    Some("1.2.3"),
  )
  assert_eq(
    extract_mod_version("version_extra = \"9.9.9\"\nversion = \"0.4.0\"\r\n"),
    Some("0.4.0"),
  )
  assert_eq(extract_mod_version("version = \"\"\n"), None)
  assert_eq(extract_mod_version("name = \"x\"\n"), None)
}

///|
test "version_text and help_text are embedded from moon.mod and HELP.md" {
  assert_eq(version_text(), "loomark 0.1.0")
  assert_true(help_text().contains("# loomark"))
  assert_true(help_text().contains("## Usage"))
  assert_true(help_text().contains("## Exit Codes"))
  assert_true(help_text().contains("## Edit Spec Examples"))
}
