///|
test "ignored files" {
  let ignored = Ignored::parse(
    (
      #|# notes for people
      #|README.md
      #|private/
      #|/top.md
      #|work/*.md
      #|**/draft-*.md
      #|old/**
      #|
    ),
  )
  let covered = path => ignored.covers(path)
  for
    path in [
      "README.md", "a/README.md", "private/x.md", "a/private/b/x.md", "top.md", "work/x.md",
      "draft-.md", "a/b/draft-1.md", "old/a/x.md",
    ] {
    assert_true(covered(path), msg=path)
  }
  for
    path in [
      "readme.md", "README.md.md", "private.md", "a/top.md", "work/a/x.md", "a/work/x.md",
      "a/draft.md", "old.md", "a/old/x.md",
    ] {
    assert_false(covered(path), msg=path)
  }
}

///|
test "a pattern that would be misread is refused" {
  for
    pattern in [
      "!a.md", "a?.md", "[ab].md", "a\\ b", "/", "a//b", "../a", "a**b",
    ] {
    let answer = try Ignored::parse("ok.md\n\{pattern}") catch {
      UnsupportedPattern(line~, pattern=found) => (line, found)
    } noraise {
      _ => (0, "accepted")
    }
    assert_eq(answer, (2, pattern))
  }
}

///|
test "names inside one part of a path" {
  for
    row in [
      ("*", "", true),
      ("a*", "a", true),
      ("*.md", ".md", true),
      ("a*b*c", "abc", true),
      ("a*b*c", "axbxbc", true),
      ("a*a", "a", false),
      ("*b*b", "ab", false),
      ("a*c", "ab", false),
    ] {
    assert_eq(name_matches(row.0, row.1), row.2, msg="\{row.0} \{row.1}")
  }
}

///|
test "a file name comes from the first words and stays in the folder" {
  for
    row in [
      ("# Plan\n\ntext", "Plan"),
      ("\n\n  ## Weekly notes  ", "Weekly notes"),
      ("###\nnext", "next"),
      ("../../etc/passwd", "etc passwd"),
      (".hidden", "hidden"),
      ("a/b\tc", "a b c"),
      ("C:\\Draft", "C: Draft"),
      ("", "untitled"),
      ("/", "untitled"),
      ("note.recovery", "note recovery"),
      ("日本語の題", "日本語の題"),
      ("x".repeat(500), "x".repeat(50)),
    ] {
    assert_eq(base_name(heading(row.0)), row.1)
  }
  assert_eq([numbered("Plan", 1), numbered("Plan", 2)], ["Plan.md", "Plan-2.md"])
}

///|
test "names of Recoveries" {
  assert_eq(recovery_path("a/note.md", 1), "a/note.recovery.md")
  assert_eq(recovery_path("a/note.md", 2), "a/note.recovery-2.md")
  let long = "a/\{"界".repeat(84)}.md"
  assert_eq(recovery_path(long, 1), "a/\{"界".repeat(76)}.recovery.md")
  assert_true(@protocol.is_recovery("a/note.recovery-12.md"))
  assert_false(
    @protocol.is_recovery("recovery.md") ||
    @protocol.is_recovery("a.recovery-.md"),
  )
}

///|
test "the local changes that the current text lacks" {
  let before = "# T\n\nCall Mia\n\nBuy milk\n\nend"
  let recovery = "# T\n\nCall Mia on Friday\n\nBuy milk\nand tea\n"
  let changes = current => missing_changes(before~, recovery~, current~)
  assert_eq(changes(before), [
    ("Call Mia", "Call Mia on Friday"),
    ("Buy milk", "Buy milk\nand tea"),
    ("end", ""),
  ])
  // There is always a text to look for.
  assert_eq(
    missing_changes(before="a\n\nb", recovery="top\na\n\nx\nb", current=""),
    [("a", "top\na"), ("a\n", "a\n\nx")],
  )
  assert_eq(missing_changes(before="\na", recovery="top\n\na", current=""), [
    ("\na", "top\n\na"),
  ])
  // Already done in the same way.
  assert_eq(changes("# T\n\nCall Mia on Friday\n\nBuy milk\n\nend"), [
    ("Buy milk", "Buy milk\nand tea"),
    ("end", ""),
  ])
  // Done in the cloud alone, so not a local change.
  assert_eq(changes("# Title\n\nCall Mia\n\nBuy milk\n\nend").length(), 3)
  assert_eq(changes(recovery), [])
}

///|
test "what to do with a linked document" {
  let decide = (file, cloud) => decide(file~, agreed="a", cloud~)
  assert_true(decide(Some("a"), Some("a")) is Nothing)
  assert_true(decide(Some("b"), Some("b")) is Agree)
  assert_true(decide(Some("a"), Some("b")) is Receive)
  assert_true(decide(Some("b"), Some("a")) is Send)
  assert_true(decide(Some("b"), Some("c")) is KeepBoth)
  assert_true(decide(None, Some("a")) is DeleteInCloud)
  assert_true(decide(None, Some("b")) is Receive)
  assert_true(decide(Some("a"), None) is DeleteFile)
  assert_true(decide(Some("b"), None) is Unlink)
  assert_true(decide(None, None) is Unlink)
}

///|
test "renamed files" {
  let text = "# A\n\none\ntwo\nthree"
  // The same text, though another file is alike.
  assert_eq(
    find_renamed([(1, "a.md", text)], [
      ("x.md", text),
      ("y.md", text + "\nfour"),
    ]),
    [(1, "x.md")],
  )
  // Renamed and edited at once.
  assert_eq(
    find_renamed([(1, "a.md", text)], [("x.md", "# B\n\none\ntwo\nthree")]),
    [(1, "x.md")],
  )
  // The text says more than the name.
  assert_eq(
    find_renamed([(1, "a.md", text)], [("A.md", "other"), ("y.md", text)]),
    [(1, "y.md")],
  )
  // Another spelling of the same name.
  assert_eq(find_renamed([(1, "a.md", text)], [("A.md", "other")]), [
    (1, "A.md"),
  ])
  // Nobody can tell which.
  assert_eq(
    find_renamed([(1, "a.md", text)], [("x.md", text), ("y.md", text)]),
    [],
  )
  assert_eq(
    find_renamed([(1, "a.md", text), (2, "b.md", text)], [("x.md", text)]),
    [],
  )
  assert_eq(find_renamed([(1, "a.md", text)], [("x.md", "# B\n\nother")]), [])
  assert_eq(find_renamed([(1, "a.md", "a")], [("x.md", "")]), [])
}

///|
test "where a document goes" {
  let path = value => Some(@protocol.DocumentPath::parse(value))
  let (a, b, c) = (path("a.md"), path("b.md"), path("c.md"))
  let action = (here, agreed, cloud) => {
    match compare_paths(here~, agreed~, cloud~) {
      AgreeOnPath => "agree"
      SendPath => "send"
      FollowCloud => "follow"
    }
  }
  for
    row in [
      ((a, a, a), "agree"),
      // Both moved it to the same place, or never agreed before.
      ((b, a, b), "agree"),
      ((a, None, a), "agree"),
      ((path("A.md"), a, a), "agree"),
      ((b, a, a), "send"),
      ((a, None, None), "send"),
      ((a, a, b), "follow"),
      ((b, a, c), "follow"),
      ((a, None, b), "follow"),
      ((None, a, a), "send"),
      ((None, a, b), "follow"),
    ] {
    let ((here, agreed, cloud), expected) = row
    assert_eq(action(here, agreed, cloud), expected)
  }
}
