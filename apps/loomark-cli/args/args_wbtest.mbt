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
test "read takes one document, any scopes and a format" {
  let scope = id => @ops.ScopeId::parse(id).unwrap()
  assert_eq(
    parse_args(["read", "doc.md"]),
    Read(input=File("doc.md"), scopes=[], format=Json),
  )
  assert_eq(
    parse_args([
      "read", "-", "--scope", "doc", "--scope=abc123def456", "--format=json",
    ]),
    Read(
      input=Stdin,
      scopes=[@ops.ScopeId::doc(), scope("abc123def456")],
      format=Json,
    ),
  )
  assert_eq(
    parse_args(["read", "doc.md", "--scope", "doc", "--format", "text"]),
    Read(input=File("doc.md"), scopes=[@ops.ScopeId::doc()], format=Text),
  )
  assert_true(
    parse_err([
      "read", "doc.md", "--scope", "a", "--scope", "b", "--format", "text",
    ]),
  )
  assert_true(parse_err(["read", "doc.md", "--raw"]))
  assert_eq(parse_args(["read"]), Read(input=File("."), scopes=[], format=Json))
  assert_true(parse_err(["read", "--scope", "doc"]))
}

///|
test "sync takes a folder, and names it to start" {
  assert_eq(parse_args(["sync"]), Sync(place=".", start=false))
  assert_eq(parse_args(["sync", "a b"]), Sync(place="a b", start=false))
  for args in [["sync", "--start", "notes"], ["sync", "--start=notes"]] {
    assert_eq(parse_args(args), Sync(place="notes", start=true))
  }
  for
    args in [
      ["sync", "--start"],
      ["sync", "--start", "--help"],
      ["sync", "a", "b"],
      ["sync", "--dry-run"],
    ] {
    assert_true(parse_err(args))
  }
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
    Edit(input=File("doc.md"), spec=From(Stdin), dry_run=false, format=Json),
  )
  assert_true(parse_err(["edit", "-", "--spec", "-"]))
  assert_true(parse_err(["edit", "doc.md", "--spec", "s.json", "-j", "{}"]))
  assert_true(parse_err(["edit", "doc.md"]))
}

///|
test "version_text and help_text are embedded from moon.mod and HELP.md" {
  assert_eq(version_text(), "loomark 0.1.0")
  assert_true(help_text().contains("# loomark"))
  assert_true(help_text().contains("## Usage"))
  assert_true(help_text().contains("## Results"))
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
