// Tests for text diffing utilities

///|
test "plan_splice - insert at start" {
  let old = "abc"
  let new = "xabc"
  let edit = @snapshot_text.plan_splice(old, new)
  inspect(edit.start, content="0")
  inspect(edit.end, content="0")
  inspect(edit.start + edit.text.length(), content="1")
}

///|
test "plan_splice - insert at end" {
  let old = "abc"
  let new = "abcx"
  let edit = @snapshot_text.plan_splice(old, new)
  inspect(edit.start, content="3")
  inspect(edit.end, content="3")
  inspect(edit.start + edit.text.length(), content="4")
}

///|
test "plan_splice - insert in middle" {
  let old = "abc"
  let new = "aXbc"
  let edit = @snapshot_text.plan_splice(old, new)
  inspect(edit.start, content="1")
  inspect(edit.end, content="1")
  inspect(edit.start + edit.text.length(), content="2")
}

///|
test "plan_splice - delete at start" {
  let old = "abc"
  let new = "bc"
  let edit = @snapshot_text.plan_splice(old, new)
  inspect(edit.start, content="0")
  inspect(edit.end, content="1")
  inspect(edit.start + edit.text.length(), content="0")
}

///|
test "plan_splice - delete at end" {
  let old = "abc"
  let new = "ab"
  let edit = @snapshot_text.plan_splice(old, new)
  inspect(edit.start, content="2")
  inspect(edit.end, content="3")
  inspect(edit.start + edit.text.length(), content="2")
}

///|
test "plan_splice - delete in middle" {
  let old = "abc"
  let new = "ac"
  let edit = @snapshot_text.plan_splice(old, new)
  inspect(edit.start, content="1")
  inspect(edit.end, content="2")
  inspect(edit.start + edit.text.length(), content="1")
}

///|
test "plan_splice - replace single char" {
  let old = "abc"
  let new = "aXc"
  let edit = @snapshot_text.plan_splice(old, new)
  inspect(edit.start, content="1")
  inspect(edit.end, content="2")
  inspect(edit.start + edit.text.length(), content="2")
}

///|
test "plan_splice - replace multiple chars" {
  let old = "abc"
  let new = "aXYc"
  let edit = @snapshot_text.plan_splice(old, new)
  inspect(edit.start, content="1")
  inspect(edit.end, content="2")
  inspect(edit.start + edit.text.length(), content="3")
}

///|
test "plan_splice - no change" {
  let old = "abc"
  let new = "abc"
  let edit = @snapshot_text.plan_splice(old, new)
  inspect(edit.start, content="3")
  inspect(edit.end, content="3")
  inspect(edit.start + edit.text.length(), content="3")
}

///|
test "plan_splice - empty to text" {
  let old = ""
  let new = "abc"
  let edit = @snapshot_text.plan_splice(old, new)
  inspect(edit.start, content="0")
  inspect(edit.end, content="0")
  inspect(edit.start + edit.text.length(), content="3")
}

///|
test "plan_splice - text to empty" {
  let old = "abc"
  let new = ""
  let edit = @snapshot_text.plan_splice(old, new)
  inspect(edit.start, content="0")
  inspect(edit.end, content="3")
  inspect(edit.start + edit.text.length(), content="0")
}

///|
test "plan_splice - lambda expression edit" {
  let old = "(x) => x"
  let new = "(x) => x + 1"
  let edit = @snapshot_text.plan_splice(old, new)
  inspect(edit.start, content="8")
  inspect(edit.end, content="8")
  inspect(edit.start + edit.text.length(), content="12")
}

///|
test "plan_splice - lambda parameter change" {
  let old = "(x) => x"
  let new = "(y) => y"
  let edit = @snapshot_text.plan_splice(old, new)
  inspect(edit.start, content="1")
  inspect(edit.end, content="8")
  inspect(edit.start + edit.text.length(), content="8")
}

///|
test "plan_splice - complex lambda edit" {
  let old = "(f, x) => f x"
  let new = "(f, x) => f (f x)"
  let edit = @snapshot_text.plan_splice(old, new)
  inspect(edit.start, content="12")
  inspect(edit.end, content="13")
  inspect(edit.start + edit.text.length(), content="17")
}

// --- Non-ASCII safety probes (issue #216) -------------------------------
//
// `plan_splice` computes edit
// payloads in UTF-16 code units, but the diff window must be aligned to
// grapheme-cluster boundaries so it never slices through surrogate pairs or
// combining-mark clusters.

///|
/// BMP-only input: lambda + Hiragana baseline. Must keep working both
/// before and after the grapheme-aware fix.
test "plan_splice - BMP non-ASCII (Hiragana) baseline" {
  let old = "あいう"
  let new = "あxう"
  let edit = @snapshot_text.plan_splice(old, new)
  inspect(edit.start, content="1")
  inspect(edit.end, content="2")
  inspect(edit.start + edit.text.length(), content="2")
}

///|
/// #216: two non-BMP emoji that differ only in their low surrogate
/// (U+1F600 vs U+1F601 share high surrogate U+D83D). The diff treats each
/// emoji as an indivisible grapheme and does not slice the surrogate pair.
test "#216: plan_splice handles shared high-surrogate emoji" {
  let edit = @snapshot_text.plan_splice("😀", "😁")
  inspect(edit.start, content="0")
  inspect(edit.end, content="2")
  inspect(edit.start + edit.text.length(), content="2")
}

///|
/// #216: appending a non-BMP emoji to ASCII text produces one splice whose
/// insert length spans the full UTF-16 surrogate pair.
test "#216: plan_splice reports non-BMP append as full emoji insert" {
  let old = "a"
  let new = "a😀"
  let edit = @snapshot_text.plan_splice(old, new)
  inspect(edit.start, content="1")
  inspect(edit.end, content="1")
  inspect(edit.start + edit.text.length(), content="3")
}

///|
/// #216: deleting from a decomposed acute-accented grapheme deletes the full
/// cluster rather than only the combining mark suffix.
test "#216: plan_splice deletes full NFD combining-mark cluster" {
  let old = "e\u{0301}"
  let new = "e"
  let edit = @snapshot_text.plan_splice(old, new)
  inspect(edit.start, content="0")
  inspect(edit.end, content="2")
  inspect(edit.start + edit.text.length(), content="1")
}

///|
test "ASCII append keeps Prepend and CRLF clusters intact" {
  assert_eq(@snapshot_text.plan_splice("a\u{600}", "a\u{600}b"), {
    start: 1,
    end: 2,
    text: "\u{600}b",
  })
  assert_eq(@snapshot_text.plan_splice("a\r", "a\r\n"), {
    start: 1,
    end: 2,
    text: "\r\n",
  })
}
