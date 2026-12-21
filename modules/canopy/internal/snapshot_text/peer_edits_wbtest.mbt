///|
test "peer_edits - insert at start" {
  let edits = peer_edits("abc", "xabc")
  inspect(edits.length(), content="1")
  assert_eq(edits[0], { start: 0, end: 0, text: "x", })
}

///|
test "peer_edits - insert at end" {
  let edits = peer_edits("abc", "abcx")
  inspect(edits.length(), content="1")
  assert_eq(edits[0], { start: 3, end: 3, text: "x", })
}

///|
test "peer_edits - insert in middle" {
  let edits = peer_edits("abc", "aXbc")
  inspect(edits.length(), content="1")
  assert_eq(edits[0], { start: 1, end: 1, text: "X", })
}

///|
test "peer_edits - delete at start" {
  let edits = peer_edits("abc", "bc")
  inspect(edits.length(), content="1")
  assert_eq(edits[0], { start: 0, end: 1, text: "", })
}

///|
test "peer_edits - delete at end" {
  let edits = peer_edits("abc", "ab")
  inspect(edits.length(), content="1")
  assert_eq(edits[0], { start: 2, end: 3, text: "", })
}

///|
test "peer_edits - delete in middle" {
  let edits = peer_edits("abc", "ac")
  inspect(edits.length(), content="1")
  assert_eq(edits[0], { start: 1, end: 2, text: "", })
}

///|
test "peer_edits - replace single char" {
  let edits = peer_edits("abc", "aXc")
  inspect(edits.length(), content="1")
  assert_eq(edits[0], { start: 1, end: 2, text: "X", })
}

///|
test "peer_edits - replace multiple chars" {
  let edits = peer_edits("abc", "aXYc")
  inspect(edits.length(), content="1")
  assert_eq(edits[0], { start: 1, end: 2, text: "XY", })
}

///|
test "peer_edits - no change returns empty array" {
  let edits = peer_edits("abc", "abc")
  inspect(edits.length(), content="0")
}

///|
test "peer_edits - empty to text" {
  let edits = peer_edits("", "abc")
  inspect(edits.length(), content="1")
  let e = edits[0]
  inspect(e.start, content="0")
  inspect(e.deleted_length(), content="0")
  inspect(e.text.length(), content="3")
}

///|
test "peer_edits - text to empty" {
  let edits = peer_edits("abc", "")
  inspect(edits.length(), content="1")
  let e = edits[0]
  inspect(e.start, content="0")
  inspect(e.deleted_length(), content="3")
  inspect(e.text.length(), content="0")
}

///|
test "peer_edits - both empty returns empty array" {
  let edits = peer_edits("", "")
  inspect(edits.length(), content="0")
}

///|
test "peer_edits - lambda expression edit" {
  let edits = peer_edits("(x) => x", "(x) => x + 1")
  inspect(edits.length(), content="1")
  assert_eq(edits[0], { start: 8, end: 8, text: " + 1", })
}

///|
test "peer_edits - disjoint inserts stay separate" {
  let edits = peer_edits("abcd", "XabcdY")
  inspect(edits.length(), content="2")
  inspect(edits[0].start, content="0")
  inspect(edits[0].deleted_length(), content="0")
  inspect(edits[0].text.length(), content="1")
  inspect(edits[1].start, content="5")
  inspect(edits[1].deleted_length(), content="0")
  inspect(edits[1].text.length(), content="1")
}

///|
test "peer_edits - astral prefix keeps UTF-16 edit coordinates" {
  let edits = peer_edits("😀a", "😀b")
  inspect(edits.length(), content="1")
  inspect(edits[0].start, content="2")
  inspect(edits[0].deleted_length(), content="1")
  inspect(edits[0].text.length(), content="1")
}

///|
test "peer_edits - repeated astral clusters preserve the suffix" {
  let edits = peer_edits("😀x😀", "😀y😀")
  inspect(edits.length(), content="1")
  inspect(edits[0].start, content="2")
  inspect(edits[0].deleted_length(), content="1")
  inspect(edits[0].text.length(), content="1")
}

///|
test "peer_edits - combining graphemes remain indivisible" {
  let edits = peer_edits("e\u{0301}", "o\u{0301}")
  inspect(edits.length(), content="1")
  inspect(edits[0].start, content="0")
  inspect(edits[0].deleted_length(), content="2")
  inspect(edits[0].text.length(), content="2")
}

///|
test "peer_edits - CRLF remains one grapheme edit" {
  let edits = peer_edits("a\r\nb", "a\nb")
  inspect(edits.length(), content="1")
  inspect(edits[0].start, content="1")
  inspect(edits[0].deleted_length(), content="2")
  inspect(edits[0].text.length(), content="1")
}

///|
test "peer_edits - large middles use one bounded replacement" {
  let old_text = "a".repeat(129) + "X" + "b".repeat(128)
  let new_text = "c".repeat(129) + "X" + "d".repeat(128)
  let edits = peer_edits(old_text, new_text)
  inspect(edits.length(), content="1")
  inspect(edits[0].start, content="0")
  inspect(edits[0].deleted_length(), content="258")
  inspect(edits[0].text.length(), content="258")
}
