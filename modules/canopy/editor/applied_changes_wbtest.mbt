///|
test "identical insertions move peers according to the accepted range" {
  for (start, expected_peer) in [(0, 2), (1, 1)] {
    let editor = @probe.new_test_editor("repeated")
    editor.set_text("x")
    editor.interaction.cursor_view.set_cursor("peer", 1, "Peer", "#000000")
    let parser = editor.projection.parser
    let watch : @reactive.LastGood[Unit, Unit] = parser.keep_last_good(_ => {
      Accept(())
    })
    defer watch.detach()
    let before = parser.current_snapshot()
    assert_true(editor.apply_text_edit_exact(start, 0, "x", 1000))
    assert_eq(editor.get_text(), "xx")
    assert_eq(
      editor.get_peer_cursors().get("peer").unwrap().adjusted_cursor,
      expected_peer,
    )
    guard parser.edits_between(from=before, to=parser.current_snapshot())
      is Recorded([changes]) else {
      fail("missing replay")
    }
    assert_eq(changes.iter().collect(), [{ start, end: start, text: "x", }])
  }
}

///|
test "replacements replay applied UTF-16 hunks including combining and CRLF clusters" {
  let cases : Array[(String, @text_change.Edit, String, Int32)] = [
    ("abcd", { start: 1, end: 3, text: "X", }, "aXd", 3),
    ("abcd", { start: 1, end: 3, text: "", }, "ad", 2),
    ("e\u{301}x", { start: 0, end: 2, text: "e", }, "ex", 2),
    ("a\r\nb", { start: 1, end: 3, text: "\n", }, "a\nb", 3),
  ]
  for (source, edit, expected, peer) in cases {
    let editor = @probe.new_test_editor("clusters")
    editor.set_text(source)
    editor.interaction.cursor_view.set_cursor(
      "peer",
      source.length(),
      "Peer",
      "#000000",
    )
    let parser = editor.projection.parser
    let watch : @reactive.LastGood[Unit, Unit] = parser.keep_last_good(_ => {
      Accept(())
    })
    defer watch.detach()
    let before = parser.current_snapshot()
    assert_true(
      editor.apply_text_edit_exact(
        edit.start,
        edit.end - edit.start,
        edit.text,
        1000,
      ),
    )
    let after = parser.current_snapshot()
    assert_eq(after.source, expected)
    assert_eq(
      editor.get_peer_cursors().get("peer").unwrap().adjusted_cursor,
      peer,
    )
    guard parser.edits_between(from=before, to=after) is Recorded([changes]) else {
      fail("missing replay")
    }
    assert_eq(changes.iter().collect(), [edit])
  }
}

///|
test "perf: applied exact edit and history" (b : @bench.T) {
  let editor = try! @probe.new_test_editor("edit-history")
  try! editor.set_text("x".repeat(2000))
  b.bench(() => {
    b.keep(try! editor.apply_text_edit_exact(0, 0, "x", 1000))
    b.keep(try! editor.undo())
  })
}
