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
          @ops.ScopeId::doc(),
          @ops.ScopeId::parse("abc123def456").unwrap(),
        ]),
        format=Text,
      ),
    ),
  )
  assert_eq(
    parse_args(["read", "doc.md", "--raw"]),
    Read(Raw(input=File("doc.md"), scope=@ops.ScopeId::doc())),
  )
  assert_eq(
    parse_args(["read", "doc.md", "--scope", "abc123", "--raw"]),
    Read(
      Raw(input=File("doc.md"), scope=@ops.ScopeId::parse("abc123").unwrap()),
    ),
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

///|
fn parse_err_msg(args : ArrayView[String]) -> String? {
  try {
    ignore(parse_args(args))
    None
  } catch {
    CliError(msg) => Some(msg)
  }
}

///|
test "parse_args distinguishes duplicate flags from conflicting flags and rejects empty scope" {
  assert_eq(
    parse_err_msg(["read", "doc.md", "--scope", ""]),
    Some("--scope value must be non-empty"),
  )
  assert_eq(
    parse_err_msg(["read", "doc.md", "--scope="]),
    Some("--scope value must be non-empty"),
  )
  assert_eq(
    parse_err_msg(["read", "doc.md", "--format", "json", "--format", "text"]),
    Some("duplicate --format flag"),
  )
  assert_eq(
    parse_err_msg(["read", "doc.md", "--raw", "--raw"]),
    Some("duplicate --raw flag"),
  )
  assert_eq(
    parse_err_msg(["read", "doc.md", "--raw", "--format", "json"]),
    Some("cannot combine --raw and --format"),
  )
  assert_eq(
    parse_err_msg(["edit", "doc.md", "--spec", "a.json", "--spec", "b.json"]),
    Some("duplicate --spec flag"),
  )
  assert_eq(
    parse_err_msg(["edit", "doc.md", "-j", "{}", "--json", "{}"]),
    Some("duplicate -j/--json flag"),
  )
  assert_eq(
    parse_err_msg(["edit", "doc.md", "--spec", "a.json", "-j", "{}"]),
    Some("cannot specify both --spec and -j/--json"),
  )
  assert_eq(
    parse_err_msg([
      "edit", "doc.md", "-j", "{}", "--format", "json", "--format", "text",
    ]),
    Some("duplicate --format flag"),
  )
}

///|
test "account commands parse" {
  let nearby = @account.ServerAddress::parse("http://localhost:8787").unwrap()
  assert_eq(parse_args(["login"]), Login(server=@account.public_server))
  assert_eq(
    parse_args(["login", "--server", "http://localhost:8787"]),
    Login(server=nearby),
  )
  assert_eq(
    parse_args(["login", "--server=http://localhost:8787/"]),
    Login(server=nearby),
  )
  assert_eq(parse_args(["logout"]), Logout)
  assert_eq(parse_args(["whoami"]), Whoami)
  for command in ["login", "logout", "whoami"] {
    assert_eq(parse_args([command, "--help"]), Help)
  }
}

///|
test "a token typed as an argument is refused and not repeated" {
  let token = "loomark_" + "ab".repeat(32)
  for
    args in [
      [token],
      ["login", token],
      ["login", "--token", token],
      ["login", "--server", token],
      ["login", "--server=" + token],
      ["login", "--server", "https://loomark.example", token],
      ["logout", token],
      ["whoami", token],
    ] {
    let message = try parse_args(args) catch {
      CliError(message) => message
    } noraise {
      _ => fail("accepted")
    }
    assert_false(message.contains(token))
  }
}
