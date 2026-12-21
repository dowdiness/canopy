// Real commands exercise peer and parser settlement. Shifted hints also
// check the resolver against independently specified coordinates.

///|
test "apply_local_text_change uses actual CRDT insertion for peer cursors" {
  let editor = try! @probe.new_test_editor("crdt-insert-integration")
  editor.set_text("abcd")
  editor.interaction.cursor_view.set_cursor("before", 0, "Before", "#000000")
  editor.interaction.cursor_view.set_cursor("after", 2, "After", "#000000")
  editor.interaction.cursor_view.set_cursor("end", 4, "End", "#000000")

  let old_source = editor.get_text()
  assert_true(editor.apply_text_edit_exact(0, 0, "X", 0))
  let new_source = editor.get_text()
  assert_eq(new_source, "Xabcd")
  assert_eq(
    resolve_applied_edit(old_source, new_source, {
      start: 4,
      end: 4,
      text: "X",
    }),
    { start: 0, end: 0, text: "X", },
  )
  inspect(
    editor.get_peer_cursors().get("before").unwrap().adjusted_cursor,
    content="0",
  )
  inspect(
    editor.get_peer_cursors().get("after").unwrap().adjusted_cursor,
    content="3",
  )
  inspect(
    editor.get_peer_cursors().get("end").unwrap().adjusted_cursor,
    content="5",
  )
  inspect(
    @probe.get_test_ast(editor),
    content=(
      #|Branch("", [Leaf("Xabcd")])
    ),
  )
}

///|
test "displaced hint settles peers and parser at the actual replacement" {
  let editor = try! @probe.new_test_editor("crdt-replace-integration")
  editor.set_text("abcd")
  editor.interaction.cursor_view.set_cursor("before", 0, "Before", "#000000")
  editor.interaction.cursor_view.set_cursor("inside", 2, "Inside", "#000000")
  editor.interaction.cursor_view.set_cursor("after", 4, "After", "#000000")

  // Separate the actual write from settlement so the supplied hint can
  // describe a different range than the one accepted by the authority.
  let old_source = editor.get_text()
  let before_version = editor.get_version()
  let parser = editor.projection.parser
  let watch : @reactive.LastGood[Unit, Unit] = parser.keep_last_good(_ => {
    Accept(())
  })
  defer watch.detach()
  let before = parser.current_snapshot()
  editor.authority.replace_range(@text.Range::from_ints(1, 3), "X")
  let after_version = editor.authority.doc.version()
  assert_true(after_version != before_version)
  editor.apply_local_text_change(
    old_source,
    editor.get_text(),
    { start: 0, end: 2, text: "X", },
    before_version~,
    after_version~,
  )
  assert_eq(editor.get_version(), after_version)
  let after = parser.current_snapshot()
  assert_eq(after.source, "aXd")
  guard parser.edits_between(from=before, to=after) is Recorded([changes]) else {
    fail("expected one replay for the displaced replacement")
  }
  assert_eq(changes.iter().collect(), [{ start: 1, end: 3, text: "X", }])
  inspect(
    editor.get_peer_cursors().get("before").unwrap().adjusted_cursor,
    content="0",
  )
  inspect(
    editor.get_peer_cursors().get("inside").unwrap().adjusted_cursor,
    content="2",
  )
  inspect(
    editor.get_peer_cursors().get("after").unwrap().adjusted_cursor,
    content="3",
  )
  inspect(
    @probe.get_test_ast(editor),
    content=(
      #|Branch("", [Leaf("aXd")])
    ),
  )
}

///|
test "apply_local_text_change reuses a valid ASCII insertion hint" {
  let editor = try! @probe.new_test_editor("crdt-fast-path-integration")
  editor.set_text("abcd")
  editor.interaction.cursor_view.set_cursor("after", 4, "After", "#000000")

  let old_source = editor.get_text()
  assert_true(editor.apply_text_edit_exact(2, 0, "X", 0))
  let new_source = editor.get_text()
  assert_eq(new_source, "abXcd")
  assert_true(
    known_edit_matches_source_change(old_source, new_source, {
      start: 2,
      end: 2,
      text: "X",
    }),
  )
  inspect(
    editor.get_peer_cursors().get("after").unwrap().adjusted_cursor,
    content="5",
  )
  inspect(
    @probe.get_test_ast(editor),
    content=(
      #|Branch("", [Leaf("abXcd")])
    ),
  )
}

///|
test "apply_local_text_change keeps same-character insertion ambiguity conservative" {
  let editor = try! @probe.new_test_editor("crdt-same-character-integration")
  editor.set_text("x")
  editor.interaction.cursor_view.set_cursor("peer", 1, "Peer", "#000000")

  assert_true(editor.apply_text_edit_exact(0, 0, "x", 0))
  assert_eq(editor.get_text(), "xx")
  // The snapshot resolver places this ambiguous insertion at the end.
  inspect(
    editor.get_peer_cursors().get("peer").unwrap().adjusted_cursor,
    content="1",
  )
}

///|
test "apply_local_text_change uses actual CRDT deletion" {
  let editor = try! @probe.new_test_editor("crdt-delete-integration")
  editor.set_text("abcd")
  editor.interaction.cursor_view.set_cursor("before", 0, "Before", "#000000")
  editor.interaction.cursor_view.set_cursor("inside", 2, "Inside", "#000000")
  editor.interaction.cursor_view.set_cursor("after", 4, "After", "#000000")

  let old_source = editor.get_text()
  assert_true(editor.apply_text_edit_exact(1, 2, "", 0))
  let new_source = editor.get_text()
  assert_eq(new_source, "ad")
  assert_eq(
    resolve_applied_edit(old_source, new_source, { start: 0, end: 1, text: "", }),
    { start: 1, end: 3, text: "", },
  )
  inspect(
    editor.get_peer_cursors().get("before").unwrap().adjusted_cursor,
    content="0",
  )
  inspect(
    editor.get_peer_cursors().get("inside").unwrap().adjusted_cursor,
    content="1",
  )
  inspect(
    editor.get_peer_cursors().get("after").unwrap().adjusted_cursor,
    content="2",
  )
  inspect(
    @probe.get_test_ast(editor),
    content=(
      #|Branch("", [Leaf("ad")])
    ),
  )
}

///|
test "apply_local_text_change falls back for a combining grapheme" {
  let editor = try! @probe.new_test_editor("crdt-combining-integration")
  editor.set_text("e\u{0301}x")
  editor.interaction.cursor_view.set_cursor("after", 3, "After", "#000000")

  let old_source = editor.get_text()
  assert_true(editor.apply_text_edit_exact(0, 2, "e", 0))
  let new_source = editor.get_text()
  assert_eq(new_source, "ex")
  assert_eq(
    resolve_applied_edit(old_source, new_source, { start: 1, end: 2, text: "", }),
    { start: 0, end: 2, text: "e", },
  )
  inspect(
    editor.get_peer_cursors().get("after").unwrap().adjusted_cursor,
    content="2",
  )
  inspect(
    @probe.get_test_ast(editor),
    content=(
      #|Branch("", [Leaf("ex")])
    ),
  )
}

///|
test "apply_local_text_change falls back for a CRLF transition" {
  let editor = try! @probe.new_test_editor("crdt-crlf-integration")
  editor.set_text("a\r\nb")
  editor.interaction.cursor_view.set_cursor("after", 4, "After", "#000000")

  let old_source = editor.get_text()
  assert_true(editor.apply_text_edit_exact(1, 2, "\n", 0))
  let new_source = editor.get_text()
  assert_eq(new_source, "a\nb")
  assert_eq(
    resolve_applied_edit(old_source, new_source, {
      start: 0,
      end: 1,
      text: "X",
    }),
    { start: 1, end: 3, text: "\n", },
  )
  inspect(
    editor.get_peer_cursors().get("after").unwrap().adjusted_cursor,
    content="3",
  )
}
