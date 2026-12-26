///|
test "mirror edits reconstruct the requested text across line joins and splits" {
  for
    (before, after) in [
      ("", "a\n"),
      ("a\nb", "aXb"),
      ("a\nb\nc", "a\nc"),
      ("a\nb", "a\nx\nb"),
      ("a\nb", "a\nb\n"),
      ("a\n", ""),
    ] {
    let source = @text_lines.TextLines(before)
    let edit = source.replace_text(after).unwrap()
    let reconstructed = source.lines()[:edit.first].to_owned()
    reconstructed.append(edit.inserted)
    reconstructed.append(source.lines()[edit.first + edit.removed:])
    assert_eq(reconstructed.join("\n"), after)
    assert_eq(edit.source.lines().to_owned(), reconstructed)
    assert_eq(source.lines().to_owned().join("\n"), before)
  }
}

///|
test "replacement searches can divide surrogate pairs without corrupting text" {
  let original = @text_lines.TextLines("header\n😀a\n\nlast")
  let updated = original.replace_text("header\n😃a\n\nlast").unwrap().source
  assert_eq(updated.lines().to_owned(), ["header", "😃a", "", "last"])
  assert_eq(updated.position(12).line, 3)
  assert_eq(original.lines().to_owned(), ["header", "😀a", "", "last"])
}

///|
test "successive replacements preserve line positions" {
  let sources = [
    "first\n\n```\ncode\n\nmore\n```\n\nlast", "first\n\ncode\n\nmore\n\nlast", "first\n\n    code\n\n    more\n\nlast",
    "first\n\n😀 revised\n\nlast\n", "",
  ]
  let original = @text_lines.TextLines("first\n\nlast")
  sources.fold(init=original, (previous, text) => {
    let next = previous.replace_text(text).unwrap().source
    let rebuilt = @text_lines.TextLines(text)
    assert_eq(next.lines().to_owned(), rebuilt.lines().to_owned())
    for offset in 0..<=text.length() {
      let actual = next.position(offset)
      let expected = rebuilt.position(offset)
      assert_eq((actual.line, actual.column), (expected.line, expected.column))
    }
    next
  })
  |> ignore
  assert_eq(original.lines().to_owned(), ["first", "", "last"])
}

///|
test "incremental replacement agrees with fresh TextLines across UTF-16 and newline boundaries" {
  let sources = [
    "", "a", "\n", "\n\n", "a\nb", "😀😃", "a\r\nb", "- a\n- b", "> a\n>\n> b",
    "```\na\n```\nb", "    a\n\n    b",
  ]
  for before in sources {
    let original = @text_lines.TextLines(before)
    for start in 0..<=before.length() {
      for end in start..<=before.length() {
        for inserted in ["", "x", "\n", "\n\n", "\r\n", "a\nb", "😀"] {
          let after = before.unsafe_substring(start=0, end=start) +
            inserted +
            before.unsafe_substring(start=end, end=before.length())
          let changed = original.replace_text(after)
          if after == before {
            assert_true(changed is None)
            continue
          }
          let edit = changed.unwrap()
          let rebuilt = @text_lines.TextLines(after)
          let reconstructed = original.lines()[:edit.first].to_owned()
          reconstructed.append(edit.inserted)
          reconstructed.append(original.lines()[edit.first + edit.removed:])
          assert_eq(reconstructed.join("\n"), after)
          assert_eq(edit.source.text(), after)
          assert_eq(edit.source.lines().to_owned(), rebuilt.lines().to_owned())
          for offset in 0..<=after.length() {
            assert_eq(edit.source.position(offset), rebuilt.position(offset))
          }
          for low in 0..<=after.length() {
            for high in low..<=after.length() {
              assert_eq(
                edit.source.selected_lines(start=low, end=high),
                rebuilt.selected_lines(start=low, end=high),
              )
            }
          }
          assert_eq(original.lines().to_owned().join("\n"), before)
        }
      }
    }
  }
}

///|
test "diff_edit returns None for equal strings and minimal UTF-16 Edit otherwise" {
  assert_eq(@text_lines.diff_edit("same", "same"), None)
  assert_eq(
    @text_lines.diff_edit("hello world", "hello moon world"),
    Some({ start: 6, end: 6, text: "moon ", }),
  )
  assert_eq(
    @text_lines.diff_edit("hello moon world", "hello world"),
    Some({ start: 6, end: 11, text: "", }),
  )
  assert_eq(
    @text_lines.diff_edit("日本語テスト", "日本語のテスト"),
    Some({ start: 3, end: 3, text: "の", }),
  )
}
