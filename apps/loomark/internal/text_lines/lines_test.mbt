///|
test "replacing a UTF-16 line updates following offsets without mutating the old index" {
  let original = @text_lines.TextLines("😀 one\n\nsecond\n\nthird")
  let updated = original
    .replace_text("😃 one\nnext\n\nsecond\n\nthird")
    .unwrap().source
  assert_eq(updated.text(), "😃 one\nnext\n\nsecond\n\nthird")
  assert_eq(updated.position(13).line, 3)
  assert_eq(original.position(8).line, 2)
  assert_eq(original.text(), "😀 one\n\nsecond\n\nthird")
}

///|
test "text positions after a line break belong to the following line" {
  let lines = @text_lines.TextLines("ab\n\ncd")
  let start = lines.position(0)
  let line_end = lines.position(2)
  let empty = lines.position(3)
  let next = lines.position(4)
  let end = lines.position(6)
  assert_eq(lines[empty.line], "")
  assert_eq(lines[next.line], "cd")
  assert_eq((start.line, start.column), (0, 0))
  assert_eq((line_end.line, line_end.column), (0, 2))
  assert_eq((empty.line, empty.column), (1, 0))
  assert_eq((next.line, next.column), (2, 0))
  assert_eq((end.line, end.column), (2, 2))
}

///|
test "an offset outside the text raises OutsideText" {
  let raised = try {
    @text_lines.TextLines("abc").position(4) |> ignore
    None
  } catch {
    err => Some(err)
  }
  guard raised is Some(@text_lines.OutsideText(start=4, end=4, length=3)) else {
    fail("expected OutsideText(start=4, end=4, length=3)")
  }
}

///|
test "selected lines distinguish a caret from an exclusive range at a line start" {
  let source = @text_lines.TextLines("😀\n\nlast\n")
  guard source.selected_lines(start=4, end=4) is Caret(2) else {
    fail("a caret at the line start belongs to that line")
  }
  guard source.selected_lines(start=1, end=4) is Span(first=0, last=1) else {
    fail("a range excludes the line beginning at its end")
  }
  guard source.selected_lines(start=9, end=9) is Caret(3) else {
    fail("EOF after a newline belongs to the trailing empty line")
  }
  guard @text_lines.TextLines("").selected_lines(start=0, end=0) is Caret(0) else {
    fail("empty text has a caret line")
  }
}
