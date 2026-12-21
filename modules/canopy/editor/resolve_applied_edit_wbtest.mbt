///|
/// Compare a resolved edit with the canonical diff for a single matrix row.
/// The hint's inserted text is the matching slice of `new_source` when that
/// slice exists, so only its coordinates vary across the matrix.
fn assert_resolved_edit_matches(
  old_source : String,
  new_source : String,
  expected : @text_change.Edit,
  known_start : Int32,
  known_old_len : Int32,
  known_new_len : Int32,
) -> Unit raise Failure {
  let known_text = if known_start + known_new_len <= new_source.length() {
    new_source[known_start:known_start + known_new_len].to_owned()
  } else {
    "?".repeat(known_new_len)
  }
  let edit = try! resolve_applied_edit(old_source, new_source, {
    start: known_start,
    end: known_start + known_old_len,
    text: known_text,
  })
  if edit != expected {
    fail(
      "resolved edit differs: \{old_source} -> \{new_source}, known=\{known_start}/\{known_old_len}/\{known_new_len}, actual=\{edit.start}/\{edit.end}/\{edit.text}, expected=\{expected.start}/\{expected.end}/\{expected.text}",
    )
  }
}

///|
/// Exhaustively vary the supplied known edit over a small UTF-16 matrix. The
/// resolver must return the expected range, even when the hint is
/// invalid, over-wide, shifted, or ambiguous around repeated characters.
fn assert_resolve_matrix(
  old_source : String,
  new_source : String,
  expected : @text_change.Edit,
) -> Unit raise Failure {
  let old_length = old_source.length()
  let new_length = new_source.length()
  for known_start in 0..<=old_length {
    for known_old_len in 0..<=old_length {
      for known_new_len in 0..<=new_length {
        assert_resolved_edit_matches(
          old_source, new_source, expected, known_start, known_old_len, known_new_len,
        )
      }
    }
  }
}

///|
test "resolve_applied_edit preserves the canonical ASCII edit matrix" {
  let cases = [
    ("", "", 0, 0, ""),
    ("abc", "abc", 3, 3, ""),
    ("abc", "xabc", 0, 0, "x"),
    ("abc", "abcx", 3, 3, "x"),
    ("abc", "aXbc", 1, 1, "X"),
    ("abc", "ac", 1, 2, ""),
    ("abc", "aXc", 1, 2, "X"),
    ("x", "xx", 1, 1, "x"),
    ("xx", "x", 1, 2, ""),
    ("abcd", "aXcd", 1, 2, "X"),
    ("aab", "ab", 1, 2, ""),
    ("aba", "aXba", 1, 1, "X"),
  ]
  for case in cases {
    let (old_source, new_source, start, end, text) = case
    assert_resolve_matrix(old_source, new_source, { start, end, text, })
  }
}

///|
test "resolve_applied_edit preserves Unicode and line-ending boundaries" {
  let cases = [
    ("😀a", "😁a", 0, 2, "😁"),
    ("e\u{0301}x", "ex", 0, 2, "e"),
    ("👩‍💻x", "👩‍💼x", 0, 5, "👩‍💼"),
    ("🇺🇸x", "🇨🇦x", 0, 4, "🇨🇦"),
    ("a\r\nb", "a\nb", 1, 3, "\n"),
    ("a\rb", "a\nb", 1, 2, "\n"),
  ]
  for case in cases {
    let (old_source, new_source, start, end, text) = case
    assert_resolve_matrix(old_source, new_source, { start, end, text, })
  }
}

///|
test "known edit fast path is conservative around boundaries" {
  let ascii_old = "abc"
  let ascii_new = "aXc"
  let ascii_edit : @text_change.Edit = { start: 1, end: 2, text: "X", }
  assert_true(
    known_edit_matches_source_change(ascii_old, ascii_new, ascii_edit),
  )

  let repeated_old = "x"
  let repeated_new = "xx"
  let repeated_edit : @text_change.Edit = { start: 1, end: 1, text: "x", }
  assert_false(
    known_edit_matches_source_change(repeated_old, repeated_new, repeated_edit),
  )

  let unicode_old = "e\u{0301}x"
  let unicode_new = "ex"
  let unicode_edit : @text_change.Edit = { start: 0, end: 2, text: "e", }
  assert_false(
    known_edit_matches_source_change(unicode_old, unicode_new, unicode_edit),
  )

  let crlf_old = "a\r\nb"
  let crlf_new = "a\nb"
  let crlf_edit : @text_change.Edit = { start: 1, end: 3, text: "\n", }
  assert_false(known_edit_matches_source_change(crlf_old, crlf_new, crlf_edit))

  let lone_cr_old = "a\rb"
  let lone_cr_new = "a\rXb"
  let lone_cr_edit : @text_change.Edit = { start: 2, end: 2, text: "X", }
  assert_true(
    known_edit_matches_source_change(lone_cr_old, lone_cr_new, lone_cr_edit),
  )

  let lone_lf_old = "a\nb"
  let lone_lf_new = "a\nXb"
  let lone_lf_edit : @text_change.Edit = { start: 2, end: 2, text: "X", }
  assert_true(
    known_edit_matches_source_change(lone_lf_old, lone_lf_new, lone_lf_edit),
  )
}
