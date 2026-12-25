///|
let note : String = "# A\n\none\n\n# B\n\ntwo"

///|
async fn with_note(work : async (String) -> Unit) -> Unit {
  let folder = @fs.tmpdir(prefix="loomark-main-")
  defer @fs.rmdir(folder, recursive=true)
  let path = "\{folder}/note.md"
  @fs.write_file(path, note, create_mode=CreateNew)
  work(path)
}

///|
async fn succeed(arguments : Array[String]) -> Json {
  let (output, exit_code) = answer(arguments)
  assert_eq(exit_code, 0)
  let json = @json.parse(output)
  assert_true(json is { "status": "ok", .. })
  json
}

///|
/// The code of a failure, after checking the shape that all failures share.
async fn fail_with(arguments : Array[String]) -> String {
  let (output, exit_code) = answer(arguments)
  assert_eq(exit_code, 1)
  guard @json.parse(output)
    is {
      "status": "failed",
      "error": {
        "code": String(code),
        "retryable": True
        | False,
        "next": String([_, ..]),
        ..
      },
      ..
    } else {
    fail("another shape: \{output}")
  }
  code
}

///|
fn spec(hash : String, old : String) -> String {
  let json : Json = {
    "expected_hash": Json(hash),
    "scope": "doc",
    "old": Json(old),
    "new": "three",
  }
  json.stringify()
}

///|
async test "read shows a document, its scopes, and the exact text of one" {
  with_note(path => {
    guard succeed(["read", path])
      is { "scopes": [_, { "id": String(id), .. }, _], .. } else {
      fail("other scopes")
    }
    guard succeed(["read", path, "--scope", id, "--scope", "doc"])
      is { "scopes": [_, { "content": String(whole), .. }], .. } else {
      fail("no content")
    }
    assert_eq(whole, note)
    assert_eq(
      answer(["read", path, "--scope", "doc", "--format", "text"]),
      (note, 0),
    )
    let (outline, _) = answer(["read", path, "--format", "text"])
    assert_true(outline.contains("h1 A"))
  })
}

///|
async test "edit changes the file once, and only when asked to" {
  with_note(path => {
    guard succeed(["read", path]) is { "source_hash": String(hash), .. } else {
      fail("no hash")
    }
    let edit = ["edit", path, "-j", spec(hash, "two")]
    ignore(succeed([..edit, "--dry-run"]))
    assert_eq(@fs.read_file(path).text(), note)
    ignore(succeed(edit))
    assert_eq(@fs.read_file(path).text(), "# A\n\none\n\n# B\n\nthree")
    assert_eq(fail_with(edit), "stale_source")
  })
}

///|
async test "every failure has the same shape" {
  with_note(path => {
    let unreadable = path + ".latin1"
    @fs.write_file(unreadable, b"\xff", create_mode=CreateNew)
    for
      row in [
        (["bogus"], "invalid_arguments"),
        (["read", "--scope", "doc"], "invalid_arguments"),
        (["read", path + "x"], "unreadable_input"),
        (["read", unreadable], "invalid_encoding"),
        (["read", path, "--scope", "x"], "unknown_scope"),
        (["edit", path, "-j", "{"], "invalid_spec"),
        (["edit", path, "--spec", path + "x"], "unreadable_input"),
        (["edit", path, "--spec", unreadable], "invalid_encoding"),
        (["edit", path, "-j", spec("x", "two")], "stale_source"),
        (["whoami", "x"], "invalid_arguments"),
      ] {
      assert_eq(fail_with(row.0), row.1)
    }
  })
}

///|
test "the status, the exit status and what was found" {
  let conflict : Map[String, Json] = { "sent": ["a.md"], "attention": ["b.md"] }
  assert_eq(
    Output::Found({ "sent": ["a.md"] }, error=None).print(),
    ("{\"status\":\"ok\",\"sent\":[\"a.md\"]}\n", 0),
  )
  assert_eq(
    Output::Found(conflict, error=None).print(),
    (
      "{\"status\":\"attention\",\"sent\":[\"a.md\"],\"attention\":[\"b.md\"]}\n",
      2,
    ),
  )
  // A failure hides nothing that was done before it.
  assert_eq(
    Output::Found(conflict, error=Some({ "code": "timed_out" })).print(),
    (
      "{\"status\":\"failed\",\"sent\":[\"a.md\"],\"attention\":[\"b.md\"],\"error\":{\"code\":\"timed_out\"}}\n",
      1,
    ),
  )
}
