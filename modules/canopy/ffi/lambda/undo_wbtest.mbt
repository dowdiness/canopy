///|
test "custom capture window, clear and tracking reach the editor" {
  let h = create_editor_with_undo("capture", 10)
  defer destroy_editor(h)
  assert_eq(undo_and_export_json(h), "")
  assert_eq(redo_and_export_json(h), "")
  insert_and_record(h, "a", 100)
  insert_and_record(h, "b", 109)
  insert_and_record(h, "cd", 119)
  assert_true(undo_manager_undo(h))
  assert_eq(get_text(h), "ab")
  assert_true(undo_manager_undo(h))
  assert_eq(get_text(h), "")
  assert_true(undo_manager_redo(h))
  undo_manager_clear(h)
  assert_false(undo_manager_can_undo(h))
  assert_false(undo_manager_can_redo(h))
  undo_manager_set_tracking(h, false)
  insert_and_record(h, "!", 120)
  assert_false(undo_manager_can_undo(h))
  undo_manager_set_tracking(h, true)
  insert_and_record(h, "?", 121)
  assert_true(undo_manager_undo(h))
  assert_eq(get_text(h), "!ab")
}

///|
test "all-stale undo exports an empty string" {
  let writer = create_editor_with_undo("stale", 500)
  defer destroy_editor(writer)
  let peer = create_editor_with_undo("delete", 500)
  defer destroy_editor(peer)
  insert_and_record(writer, "a", 100)
  assert_eq(apply_sync_json(peer, export_all_json(writer)), "ok")
  assert_true(delete_and_record(peer, 101))
  assert_eq(apply_sync_json(writer, export_all_json(peer)), "ok")
  let before = get_version_json(writer)
  assert_eq(undo_and_export_json(writer), "")
  assert_eq(redo_and_export_json(writer), "")
  assert_eq(get_version_json(writer), before)
}

///|
test "source-equal undo and redo export causal changes for a peer" {
  let writer = create_editor_with_undo("equal", 500)
  defer destroy_editor(writer)
  let peer = create_editor_with_undo("reader", 500)
  defer destroy_editor(peer)
  set_text(writer, "a😀b")
  assert_true(
    lambda_registry.get(writer).unwrap().editor.apply_text_edit_exact(
      1, 2, "😀", 100,
    ),
  )
  assert_eq(apply_sync_json(peer, export_all_json(writer)), "ok")
  for undo in [true, false] {
    let before = get_version_json(writer)
    let delta = if undo {
      undo_and_export_json(writer)
    } else {
      redo_and_export_json(writer)
    }
    assert_true(delta != "")
    assert_true(get_version_json(writer) != before)
    assert_eq(apply_sync_json(peer, delta), "ok")
    assert_eq(get_version_json(peer), get_version_json(writer))
    assert_eq(get_text(peer), "a😀b")
    assert_eq(get_text(writer), "a😀b")
  }
}
