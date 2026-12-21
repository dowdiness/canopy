// Parity tests: merge_to_edits must produce the same Edit as compute_edit
// for single-change (old, new) pairs.
// For no-change pairs, merge_to_edits returns [] (loom optimization).

///|
test "merge_to_edits - insert at start" {
  let edits = merge_to_edits("abc", "xabc")
  inspect(edits.length(), content="1")
  let e = edits[0]
  let expected = compute_edit("abc", "xabc")
  assert_eq(e.start, expected.start)
  assert_eq(e.deleted_length(), expected.deleted_length())
  assert_eq(e.text.length(), expected.text.length())
}

///|
test "merge_to_edits - insert at end" {
  let edits = merge_to_edits("abc", "abcx")
  inspect(edits.length(), content="1")
  let e = edits[0]
  let expected = compute_edit("abc", "abcx")
  assert_eq(e.start, expected.start)
  assert_eq(e.deleted_length(), expected.deleted_length())
  assert_eq(e.text.length(), expected.text.length())
}

///|
test "merge_to_edits - insert in middle" {
  let edits = merge_to_edits("abc", "aXbc")
  inspect(edits.length(), content="1")
  let e = edits[0]
  let expected = compute_edit("abc", "aXbc")
  assert_eq(e.start, expected.start)
  assert_eq(e.deleted_length(), expected.deleted_length())
  assert_eq(e.text.length(), expected.text.length())
}

///|
test "merge_to_edits - delete at start" {
  let edits = merge_to_edits("abc", "bc")
  inspect(edits.length(), content="1")
  let e = edits[0]
  let expected = compute_edit("abc", "bc")
  assert_eq(e.start, expected.start)
  assert_eq(e.deleted_length(), expected.deleted_length())
  assert_eq(e.text.length(), expected.text.length())
}

///|
test "merge_to_edits - delete at end" {
  let edits = merge_to_edits("abc", "ab")
  inspect(edits.length(), content="1")
  let e = edits[0]
  let expected = compute_edit("abc", "ab")
  assert_eq(e.start, expected.start)
  assert_eq(e.deleted_length(), expected.deleted_length())
  assert_eq(e.text.length(), expected.text.length())
}

///|
test "merge_to_edits - delete in middle" {
  let edits = merge_to_edits("abc", "ac")
  inspect(edits.length(), content="1")
  let e = edits[0]
  let expected = compute_edit("abc", "ac")
  assert_eq(e.start, expected.start)
  assert_eq(e.deleted_length(), expected.deleted_length())
  assert_eq(e.text.length(), expected.text.length())
}

///|
test "merge_to_edits - replace single char" {
  let edits = merge_to_edits("abc", "aXc")
  inspect(edits.length(), content="1")
  let e = edits[0]
  let expected = compute_edit("abc", "aXc")
  assert_eq(e.start, expected.start)
  assert_eq(e.deleted_length(), expected.deleted_length())
  assert_eq(e.text.length(), expected.text.length())
}

///|
test "merge_to_edits - replace multiple chars" {
  let edits = merge_to_edits("abc", "aXYc")
  inspect(edits.length(), content="1")
  let e = edits[0]
  let expected = compute_edit("abc", "aXYc")
  assert_eq(e.start, expected.start)
  assert_eq(e.deleted_length(), expected.deleted_length())
  assert_eq(e.text.length(), expected.text.length())
}

///|
test "merge_to_edits - no change returns empty array" {
  // loom's text_to_delta optimizes identical strings to []
  // (unlike compute_edit which returns a no-op Edit at the end)
  let edits = merge_to_edits("abc", "abc")
  inspect(edits.length(), content="0")
}

///|
test "merge_to_edits - empty to text" {
  let edits = merge_to_edits("", "abc")
  inspect(edits.length(), content="1")
  let e = edits[0]
  inspect(e.start, content="0")
  inspect(e.deleted_length(), content="0")
  inspect(e.text.length(), content="3")
}

///|
test "merge_to_edits - text to empty" {
  let edits = merge_to_edits("abc", "")
  inspect(edits.length(), content="1")
  let e = edits[0]
  inspect(e.start, content="0")
  inspect(e.deleted_length(), content="3")
  inspect(e.text.length(), content="0")
}

///|
test "merge_to_edits - both empty returns empty array" {
  let edits = merge_to_edits("", "")
  inspect(edits.length(), content="0")
}

///|
test "merge_to_edits - lambda expression edit" {
  let edits = merge_to_edits("(x) => x", "(x) => x + 1")
  inspect(edits.length(), content="1")
  let e = edits[0]
  let expected = compute_edit("(x) => x", "(x) => x + 1")
  assert_eq(e.start, expected.start)
  assert_eq(e.deleted_length(), expected.deleted_length())
  assert_eq(e.text.length(), expected.text.length())
}

///|
test "merge_to_edits - disjoint inserts stay separate" {
  let edits = merge_to_edits("abcd", "XabcdY")
  inspect(edits.length(), content="2")
  inspect(edits[0].start, content="0")
  inspect(edits[0].deleted_length(), content="0")
  inspect(edits[0].text.length(), content="1")
  inspect(edits[1].start, content="5")
  inspect(edits[1].deleted_length(), content="0")
  inspect(edits[1].text.length(), content="1")
}

///|
test "merge_to_edits - astral prefix keeps UTF-16 edit coordinates" {
  let edits = merge_to_edits("😀a", "😀b")
  inspect(edits.length(), content="1")
  inspect(edits[0].start, content="2")
  inspect(edits[0].deleted_length(), content="1")
  inspect(edits[0].text.length(), content="1")
}

///|
test "merge_to_edits - repeated astral clusters preserve the suffix" {
  let edits = merge_to_edits("😀x😀", "😀y😀")
  inspect(edits.length(), content="1")
  inspect(edits[0].start, content="2")
  inspect(edits[0].deleted_length(), content="1")
  inspect(edits[0].text.length(), content="1")
}

///|
test "merge_to_edits - combining graphemes remain indivisible" {
  let edits = merge_to_edits("e\u{0301}", "o\u{0301}")
  inspect(edits.length(), content="1")
  inspect(edits[0].start, content="0")
  inspect(edits[0].deleted_length(), content="2")
  inspect(edits[0].text.length(), content="2")
}

///|
test "merge_to_edits - CRLF remains one grapheme edit" {
  let edits = merge_to_edits("a\r\nb", "a\nb")
  inspect(edits.length(), content="1")
  inspect(edits[0].start, content="1")
  inspect(edits[0].deleted_length(), content="2")
  inspect(edits[0].text.length(), content="1")
}

///|
test "merge_to_edits - large middles use one bounded replacement" {
  let old_text = "a".repeat(129) + "X" + "b".repeat(128)
  let new_text = "c".repeat(129) + "X" + "d".repeat(128)
  let edits = merge_to_edits(old_text, new_text)
  inspect(edits.length(), content="1")
  inspect(edits[0].start, content="0")
  inspect(edits[0].deleted_length(), content="258")
  inspect(edits[0].text.length(), content="258")
}
