// Tests for SyncEditor undo/redo operations

///|
test "undo: empty stack reports not undoable" {
  let se = try! @probe.new_test_editor("agent1")
  inspect(se.can_undo(), content="false")
  inspect(se.can_redo(), content="false")
}

///|
test "undo: insert then undo restores" {
  let se = try! @probe.new_test_editor("agent1")
  try! se.insert_and_record("hello", 1000)
  inspect(se.get_text(), content="hello")
  inspect(se.can_undo(), content="true")
  let undone = se.undo()
  inspect(undone, content="true")
  inspect(se.get_text(), content="")
}

///|
test "undo: redo after undo" {
  let se = try! @probe.new_test_editor("agent1")
  try! se.insert_and_record("hello", 1000)
  inspect(se.undo(), content="true")
  inspect(se.get_text(), content="")
  inspect(se.can_redo(), content="true")
  inspect(se.redo(), content="true")
  inspect(se.get_text(), content="hello")
}

///|
test "undo: redo cleared on new edit" {
  let se = try! @probe.new_test_editor("agent1")
  try! se.insert_and_record("a", 1000)
  inspect(se.undo(), content="true")
  inspect(se.get_text(), content="")
  inspect(se.can_redo(), content="true")
  // New edit should clear the redo stack
  try! se.insert_and_record("b", 2000)
  inspect(se.can_redo(), content="false")
}

///|
test "undo: tracking suppression" {
  let se = try! @probe.new_test_editor("agent1")
  se.set_tracking(false)
  try! se.insert_and_record("x", 1000)
  se.set_tracking(true)
  // The edit was not recorded because tracking was disabled
  inspect(se.can_undo(), content="false")
  inspect(se.get_text(), content="x")
}

///|
test "undo: backspace and record" {
  let se = try! @probe.new_test_editor("agent1")
  try! se.insert_and_record("ab", 1000)
  inspect(se.get_text(), content="ab")
  // Cursor is at 2 after insert, backspace deletes "b"
  let deleted = se.backspace_and_record(2000)
  inspect(deleted, content="true")
  inspect(se.get_text(), content="a")
  let undone = se.undo()
  inspect(undone, content="true")
  inspect(se.get_text(), content="ab")
}

///|
test "undo: delete and record" {
  let se = try! @probe.new_test_editor("agent1")
  try! se.insert_and_record("ab", 1000)
  inspect(se.get_text(), content="ab")
  // Move cursor to position 0, then delete forward removes "a"
  se.move_cursor(0)
  let deleted = se.delete_and_record(2000)
  inspect(deleted, content="true")
  inspect(se.get_text(), content="b")
  let undone = se.undo()
  inspect(undone, content="true")
  inspect(se.get_text(), content="ab")
}

///|
test "undo: multiple undos in sequence" {
  let se = try! @probe.new_test_editor("agent1")
  try! se.insert_and_record("a", 1000)
  try! se.insert_and_record("b", 2000)
  try! se.insert_and_record("c", 3000)
  inspect(se.get_text(), content="abc")
  inspect(se.undo(), content="true")
  inspect(se.get_text(), content="ab")
  inspect(se.undo(), content="true")
  inspect(se.get_text(), content="a")
  inspect(se.undo(), content="true")
  inspect(se.get_text(), content="")
  // No more undos
  inspect(se.can_undo(), content="false")
}

///|
test "undo: clear stacks" {
  let se = try! @probe.new_test_editor("agent1")
  try! se.insert_and_record("hello", 1000)
  inspect(se.can_undo(), content="true")
  se.clear_undo()
  inspect(se.can_undo(), content="false")
  inspect(se.can_redo(), content="false")
  // Text remains intact after clearing undo stacks
  inspect(se.get_text(), content="hello")
}

///|
test "history exports only the settled command and is empty at either limit" {
  let writer = @probe.new_test_editor("history-writer")
  let peer = @probe.new_test_editor("history-peer")
  writer.set_text("base")
  assert_true(writer.undo_and_export() is None)
  assert_true(writer.redo_and_export() is None)
  writer.insert_and_record("!", 1000)
  peer.apply_sync(writer.export_all())
  guard writer.undo_and_export() is Some(inverse) else { fail("missing undo") }
  assert_eq(inverse.op_count(), 1)
  peer.apply_sync(inverse)
  assert_eq(peer.get_text(), "base")
  assert_eq(peer.get_version(), writer.get_version())
  assert_true(writer.undo_and_export() is None)
  guard writer.redo_and_export() is Some(forward) else { fail("missing redo") }
  assert_eq(forward.op_count(), 1)
  peer.apply_sync(forward)
  assert_eq(peer.get_text(), "base!")
  assert_eq(peer.get_version(), writer.get_version())
  assert_true(writer.redo_and_export() is None)
}

///|
test "tracking stays disabled across admission until explicitly enabled" {
  let writer = @probe.new_test_editor("suppressed")
  let peer = @probe.new_test_editor("remote")
  writer.set_tracking(false)
  peer.set_text("a")
  writer.apply_sync(peer.export_all())
  writer.insert_at(1, "b", 1000)
  assert_false(writer.can_undo())
  writer.set_tracking(true)
  writer.insert_at(2, "c", 1001)
  assert_true(writer.undo())
  assert_eq(writer.get_text(), "ab")
}

///|
test "typing uses a strict rolling capture window and indivisible commands" {
  let editor = @probe.new_test_editor("timeout")
  editor.insert_and_record("a", 1000)
  editor.insert_and_record("b", 1499)
  editor.insert_and_record("cd", 1999)
  assert_true(editor.undo())
  assert_eq(editor.get_text(), "ab")
  assert_true(editor.undo())
  assert_eq(editor.get_text(), "")
  let separate = @probe.new_test_editor("zero", capture_timeout_ms=0)
  separate.insert_and_record("ab", 1000)
  separate.insert_and_record("cd", 1000)
  assert_true(separate.undo())
  assert_eq(separate.get_text(), "ab")
  assert_true(separate.undo())
  assert_eq(separate.get_text(), "")
}

///|
test "unrecorded and remote writes close capture, duplicate delivery keeps it open" {
  let editor = @probe.new_test_editor("local")
  let peer = @probe.new_test_editor("peer")
  editor.insert_and_record("a", 1000)
  editor.insert("!")
  editor.insert_and_record("b", 1001)
  peer.apply_sync(editor.export_all())
  peer.insert_at(3, "?", 1002)
  let message = peer.export_all()
  editor.apply_sync(message)
  editor.insert_at(4, "c", 1003)
  editor.apply_sync(message)
  assert_true(editor.apply_text_edit_exact(5, 0, "", 1004))
  editor.insert_at(5, "d", 1005)
  assert_true(editor.undo())
  assert_eq(editor.get_text(), "a!b?")
  assert_true(editor.undo())
  assert_eq(editor.get_text(), "a!?")
  editor.insert("z")
  assert_true(editor.can_redo())
  assert_true(editor.undo())
  assert_eq(editor.get_text(), "!?z")
}

///|
test "all-stale history has no export or revision and partial compensation stays selective" {
  for source in ["a", "ab"] {
    let editor = @probe.new_test_editor("writer")
    let peer = @probe.new_test_editor("deleter")
    editor.insert_and_record("a", 1000)
    if source == "ab" {
      editor.insert_and_record("b", 1001)
    }
    peer.apply_sync(editor.export_all())
    assert_true(peer.delete_at(0, 1002))
    editor.apply_sync(peer.export_all())
    let version = editor.get_version()
    let revision = editor.parser_snapshot().read_or_abort().revision
    if source == "a" {
      assert_true(editor.undo_and_export() is None)
      assert_false(editor.can_redo())
      assert_eq(editor.get_version(), version)
      assert_eq(editor.parser_snapshot().read_or_abort().revision, revision)
    } else {
      assert_true(editor.undo())
      assert_eq(editor.get_text(), "")
      assert_true(editor.redo())
      assert_eq(editor.get_text(), "b")
    }
  }
}

///|
test "pending history and refused input leave the current capture open" {
  let writer = @probe.new_test_editor("typing")
  let peer = @probe.new_test_editor("delayed")
  peer.set_text("a")
  let cut = peer.get_version()
  peer.insert("b")
  writer.insert_and_record("x", 1000)
  let base = writer.get_version()
  let report = writer.admit(peer.export_since(cut))
  assert_eq(report.pending_operations(), 1)
  assert_eq(writer.get_version(), base)
  let malformed = Bytes::from_array([0x00, 0xD8]).to_unchecked_string()
  assert_false(writer.apply_text_edit_exact(0, 0, malformed, 1498))
  assert_eq(writer.get_cursor(), 1)
  writer.insert_and_record("y", 1499)
  assert_true(writer.undo())
  assert_eq(writer.get_text(), "")
}

///|
test "a structural batch fences typing on each side" {
  let editor = @probe.new_test_editor("isolated")
  editor.insert_and_record("ab", 1000)
  editor.apply_span_edits(
    [
      { start: 0, delete_len: 0, inserted: "x", },
      { start: 2, delete_len: 0, inserted: "y", },
    ],
    MoveCursor(position=4),
    1001,
  )
  editor.insert_and_record("!", 1002)
  assert_true(editor.undo())
  assert_eq(editor.get_text(), "xaby")
  assert_true(editor.undo())
  assert_eq(editor.get_text(), "ab")
  assert_true(editor.undo())
  assert_eq(editor.get_text(), "")
}
