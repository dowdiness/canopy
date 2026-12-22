// Whitebox tests for position-based edit API (insert_at / delete_at).

///|
fn assert_range_change(
  change : @text_change.Edit,
  start : Int32,
  delete_len : Int32,
  inserted : String,
) -> Unit {
  if change.start != start ||
    change.deleted_length() != delete_len ||
    change.text != inserted {
    abort("edit fields differ from expected values")
  }
}

///|
test "set_text_with_change returns the applied splice" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.set_text("hello")
  let (change, accepted) = editor.set_text_with_change("hello!")
  assert_true(accepted)
  assert_range_change(change, 5, 0, "!")
  inspect(editor.get_text(), content="hello!")
}

///|
test "set_text_with_change returns a replacement splice" {
  let editor = try! @probe.new_test_editor("replacement-agent")
  editor.set_text("hello")
  let (change, accepted) = editor.set_text_with_change("jello")
  assert_true(accepted)
  assert_range_change(change, 0, 1, "j")
  inspect(editor.get_text(), content="jello")
}

///|
test "set_text_with_change preserves grapheme-aware append fallbacks" {
  let combining = try! @probe.new_test_editor("combining-agent")
  combining.set_text("e")
  let (combining_change, combining_accepted) = combining.set_text_with_change(
    "é",
  )
  assert_true(combining_accepted)
  assert_range_change(combining_change, 0, 1, "é")
  inspect(combining.get_text(), content="é")

  let crlf = try! @probe.new_test_editor("crlf-agent")
  crlf.set_text("\r")
  let (crlf_change, crlf_accepted) = crlf.set_text_with_change("\r\n")
  assert_true(crlf_accepted)
  assert_range_change(crlf_change, 0, 1, "\r\n")
  inspect(crlf.get_text(), content="\r\n")

  let emoji_append = try! @probe.new_test_editor("emoji-append-agent")
  emoji_append.set_text("a😀")
  let (emoji_append_change, emoji_append_accepted) = emoji_append.set_text_with_change(
    "a😀x",
  )
  assert_true(emoji_append_accepted)
  assert_range_change(emoji_append_change, 3, 0, "x")
  inspect(emoji_append.get_text(), content="a😀x")

  let emoji_insert = try! @probe.new_test_editor("emoji-insert-agent")
  emoji_insert.set_text("a")
  let (emoji_insert_change, emoji_insert_accepted) = emoji_insert.set_text_with_change(
    "a😀",
  )
  assert_true(emoji_insert_accepted)
  assert_range_change(emoji_insert_change, 1, 0, "😀")
  inspect(emoji_insert.get_text(), content="a😀")
}

///|
test "insert_at inserts at specified position without moving cursor" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.set_text("hello")
  editor.move_cursor(0) // cursor at start
  editor.insert_at(5, "!", 0) // insert at end
  inspect(editor.get_text(), content="hello!")
  inspect(editor.get_cursor(), content="0") // cursor unchanged
}

///|
test "forward delete preserves observer cursor moves" {
  for recorded in [false, true] {
    let editor = @probe.new_test_editor("delete-cursor")
    editor.set_text("abc")
    editor.move_cursor(0)
    let (deleted, accepted) = editor.observe_projection_during(
      phase => if phase is AuthorityAccepted { try! editor.move_cursor(2) },
      () => {
        if recorded {
          editor.delete_and_record(1000)
        } else {
          editor.delete()
        }
      },
    )
    assert_true(deleted && accepted)
    assert_eq(editor.get_text(), "bc")
    assert_eq(editor.get_cursor(), 2)
  }
}

///|
test "delete_at deletes at specified position without moving cursor" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.set_text("hello!")
  editor.move_cursor(0)
  let deleted = editor.delete_at(5, 0) // delete '!' at position 5
  inspect(deleted, content="true")
  inspect(editor.get_text(), content="hello")
  inspect(editor.get_cursor(), content="0")
}

///|
test "insert_at in middle does not move cursor" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.set_text("abcd")
  editor.move_cursor(2) // cursor in middle
  editor.insert_at(2, "X", 0) // insert at cursor position
  inspect(editor.get_text(), content="abXcd")
  // cursor stays at 2, NOT moved to 3
  inspect(editor.get_cursor(), content="2")
}

///|
test "delete_at before cursor clamps cursor to text length" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.set_text("abcde")
  editor.move_cursor(4) // cursor at position 4
  let deleted = editor.delete_at(1, 0) // delete 'b' at position 1
  inspect(deleted, content="true")
  inspect(editor.get_text(), content="acde")
  // The original numeric cursor still fits.
  inspect(editor.get_cursor(), content="4")
}

///|
test "insert_at records undo" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.set_text("abc")
  editor.move_cursor(0)
  editor.insert_at(3, "d", 1000)
  inspect(editor.get_text(), content="abcd")
  let undone = editor.undo()
  inspect(undone, content="true")
  inspect(editor.get_text(), content="abc")
}

///|
test "delete_at records undo" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.set_text("abcd")
  editor.move_cursor(0)
  let deleted = editor.delete_at(3, 1000) // delete 'd' at position 3
  inspect(deleted, content="true")
  inspect(editor.get_text(), content="abc")
  let undone = editor.undo()
  inspect(undone, content="true")
  inspect(editor.get_text(), content="abcd")
}

///|
test "delete_at at end of text returns false" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.set_text("abc")
  editor.move_cursor(0)
  let result = editor.delete_at(3, 0) // position == length, nothing to delete
  inspect(result, content="false")
  inspect(editor.get_text(), content="abc")
}

///|
test "insert_at with multi-char text" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.set_text("ac")
  editor.move_cursor(0)
  editor.insert_at(1, "b", 0)
  inspect(editor.get_text(), content="abc")
  inspect(editor.get_cursor(), content="0")
}

// ─── Non-ASCII safety probes (issue #216) ────────────────────────────────
//
// Surveys the editor's behavior on non-ASCII inputs so the issue #216 layers
// stay visible:
//
//   1. BMP-only inputs (combining marks): editor cursors and splice endpoints
//      stay on grapheme boundaries.
//
//   2. Surrogate-pair inputs (emoji, ZWJ family, regional indicators): parser
//      recovery and editor mutation paths must keep token/text spans from
//      slicing through the UTF-16 surrogate pair.

///|
/// BMP single-code-unit char (Japanese Hiragana). Sanity baseline.
test "insert: BMP single-code-unit char advances cursor by 1 (baseline)" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.insert("あ") catch {
    _ => ()
  }
  inspect(editor.get_text(), content="あ")
  inspect(editor.get_cursor(), content="1")
}

///|
/// #216: backspace after a combining acute accent (NFD form of "é")
/// removes the whole grapheme cluster.
test "#216: backspace removes combining grapheme" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.insert("e") catch {
    _ => ()
  }
  editor.insert("\u{0301}") catch {
    _ => ()
  } // COMBINING ACUTE
  let _ = editor.backspace()
  inspect(editor.get_text(), content="")
  inspect(editor.get_cursor(), content="0")
}

///|
test "insert combining mark leaves cursor on grapheme boundary" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.insert("e") catch {
    _ => ()
  }
  editor.insert("\u{0301}") catch {
    _ => ()
  }
  inspect(editor.get_text(), content="é")
  inspect(editor.get_cursor(), content="2")
}

///|
test "move_cursor snaps interior grapheme offset backward" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.insert("e") catch {
    _ => ()
  }
  editor.insert("\u{0301}") catch {
    _ => ()
  }
  editor.move_cursor(1)
  inspect(editor.get_cursor(), content="0")
}

///|
test "move_cursor_left_grapheme skips combining mark" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.insert("e") catch {
    _ => ()
  }
  editor.insert("\u{0301}") catch {
    _ => ()
  }
  editor.move_cursor_left_grapheme()
  inspect(editor.get_cursor(), content="0")
}

///|
test "move_cursor_right_grapheme skips combining mark" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.insert("e") catch {
    _ => ()
  }
  editor.insert("\u{0301}") catch {
    _ => ()
  }
  editor.insert("b") catch {
    _ => ()
  }
  editor.move_cursor(0)
  editor.move_cursor_right_grapheme()
  inspect(editor.get_cursor(), content="2")
}

///|
test "apply_text_edit pure insert snaps mid-cluster to previous boundary" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.insert("e") catch {
    _ => ()
  }
  editor.insert("\u{0301}") catch {
    _ => ()
  }
  editor.apply_text_edit(1, 0, "X", 0)
  inspect(editor.get_text(), content="Xé")
  inspect(editor.get_cursor(), content="1")
}

///|
test "apply_text_edit_exact rejects mid-cluster start" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.set_text("e\u{0301}")
  editor.move_cursor(0)
  let accepted = editor.apply_text_edit_exact(1, 0, "X", 0)
  inspect(accepted, content="false")
  inspect(editor.get_text(), content="é")
  inspect(editor.get_cursor(), content="0")
}

///|
test "apply_text_edit_exact accepts on-boundary splice" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.set_text("e\u{0301}")
  let accepted = editor.apply_text_edit_exact(2, 0, "X", 0)
  inspect(accepted, content="true")
  inspect(editor.get_text(), content="éX")
  inspect(
    @moji.is_grapheme_boundary(editor.get_text(), editor.get_cursor()),
    content="true",
  )
}

///|
test "insert_at preserves cursor when BMP splice fuses cluster" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.set_text("a")
  editor.move_cursor(0)
  editor.insert_at(1, "\u{0301}", 0)
  inspect(editor.get_text(), content="á")
  inspect(editor.get_cursor(), content="0")
}

///|
test "RI re-pairing snaps cursor to next grapheme boundary" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.set_text("🇯🇵🇺🇸")
  editor.apply_text_edit(4, 0, "🇮", 0)
  inspect(editor.get_text(), content="🇯🇵🇮🇺🇸")
  inspect(editor.get_cursor(), content="8")
}

///|
test "ZWJ profession join snaps preserved cursor to grapheme boundary" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.set_text("👩💻")
  editor.move_cursor(2)
  editor.insert_at(2, "\u{200D}", 0)
  inspect(editor.get_text(), content="👩‍💻")
  inspect(editor.get_cursor(), content="5")
}

///|
/// #216: insert of a surrogate-pair emoji stores the full non-BMP codepoint
/// and leaves the cursor after the grapheme.
test "#216: insert non-BMP emoji stores full emoji" {
  let editor = try! @probe.new_test_editor("test-agent")
  try! editor.insert("😀")
  inspect(editor.get_text(), content="😀")
  inspect(editor.get_cursor(), content="2")
}

///|
/// #216: ZWJ-family components are non-BMP; inserting one must not produce a
/// mid-surrogate parser recovery token.
test "#216: insert ZWJ family member stores full emoji" {
  let editor = try! @probe.new_test_editor("test-agent")
  try! editor.insert("👨")
  inspect(editor.get_text(), content="👨")
  inspect(editor.get_cursor(), content="2")
}

///|
/// #216: regional indicators are non-BMP and must stay atomic through parser
/// recovery.
test "#216: insert regional indicator stores flag half" {
  let editor = try! @probe.new_test_editor("test-agent")
  try! editor.insert("🇯")
  inspect(editor.get_text(), content="🇯")
  inspect(editor.get_cursor(), content="2")
}

///|
/// #216: `set_text` of a string containing a surrogate pair routes through
/// the same bulk text mutation path used by external bridge updates.
test "#216: set_text with non-BMP content stores full emoji" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.set_text("😀")
  inspect(editor.get_text(), content="😀")
  inspect(editor.get_cursor(), content="2")
}

///|
/// Word navigation applies the policy layer (word_nav.mbt), not raw UAX
/// boundaries: whitespace is skipped, right lands at word end.
test "word navigation: policy semantics through SyncEditor" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.set_text("foo bar")
  editor.move_cursor(0)
  editor.move_cursor_right_word()
  inspect(editor.get_cursor(), content="3") // end of "foo", not raw stop at 4
  editor.move_cursor_right_word()
  inspect(editor.get_cursor(), content="7")
  editor.move_cursor_left_word()
  inspect(editor.get_cursor(), content="4")
  editor.move_cursor_left_word()
  inspect(editor.get_cursor(), content="0")
  editor.move_cursor_left_word() // at 0: stays
  inspect(editor.get_cursor(), content="0")
}

///|
/// Word navigation post-snaps to grapheme boundaries even where a raw UAX
/// word boundary falls inside a cluster (U+0600 is Prepend/Numeric).
test "word navigation: landing snapped to grapheme boundary" {
  let editor = try! @probe.new_test_editor("test-agent")
  editor.set_text("\u{600}!")
  editor.move_cursor(0)
  editor.move_cursor_right_word()
  inspect(editor.get_cursor(), content="2") // not 1 (inside the cluster)
}

///|
test "empty exact splice moves the caret without causal or parser progress" {
  let editor = @probe.new_test_editor("empty-exact")
  editor.set_text("ab")
  let before = editor.parser_snapshot().read_or_abort()
  let version = editor.get_version()
  let phases = []
  let (accepted, observed) = editor.observe_projection_during(
    p => phases.push(p),
    () => editor.apply_text_edit_exact(1, 0, "", 1000),
  )
  assert_true(accepted)
  assert_false(observed)
  assert_true(phases.is_empty())
  assert_eq(editor.get_version(), version)
  assert_eq(editor.get_cursor(), 1)
  assert_eq(editor.parser_snapshot().read_or_abort().revision, before.revision)
  assert_false(editor.can_undo())
}

///|
test "accepted edit settles one transition before parser synchronization" {
  let editor = try! @probe.new_test_editor("transition-observation-order")
  editor.set_text("Before\n")
  let phases : Array[ProjectionObservationPhase] = []
  let (accepted, observed) = editor.observe_projection_during(
    phase => phases.push(phase),
    () => editor.apply_text_edit_exact(0, 6, "After", 0),
  )
  assert_true(accepted)
  assert_true(observed)
  assert_eq(phases, [
    ProjectionObservationPhase::AuthorityAccepted,
    ProjectionObservationPhase::CommittedTransitionSettled,
    ProjectionObservationPhase::ProjectionMirrorSynchronized,
  ])
}

///|
test "remote admission settles one transition before parser synchronization" {
  let source = try! @probe.new_test_editor("remote-transition-source")
  let target = try! @probe.new_test_editor("remote-transition-target")
  source.set_text("remote")
  let message = try! source.export_all()
  let phases : Array[ProjectionObservationPhase] = []
  let (_, accepted) = target.observe_projection_during(
    phase => phases.push(phase),
    () => target.admit(message),
  )
  assert_true(accepted)
  assert_eq(phases, [
    ProjectionObservationPhase::AuthorityAccepted,
    ProjectionObservationPhase::CommittedTransitionSettled,
    ProjectionObservationPhase::ProjectionMirrorSynchronized,
  ])
  assert_eq(target.get_text(), "remote")
}

///|
test "remote replay quarantines a changed parser base" {
  let source = @probe.new_test_editor("replay-source")
  let target = @probe.new_test_editor("replay-target")
  source.set_text("ab")
  target.apply_sync(source.export_all())
  let base = target.get_version()
  assert_true(source.apply_text_edit_exact(0, 1, "x", 0))
  let incoming = source.export_since(base)
  let phases : Array[ProjectionObservationPhase] = []
  let mut reads = 0
  let rejected = try {
    ignore(
      target.observe_projection_during(
        phase => {
          phases.push(phase)
          if phase is CommittedTransitionSettled {
            target.projection.set_parser_source("ay")
          }
        },
        () => {
          target.admit_with_policy_using_snapshot_reader(incoming, None, () => {
            reads += 1
            target.get_text()
          })
        },
      ),
    )
    false
  } catch {
    Failure::Failure(_) => true
    other => raise other
  }
  assert_true(rejected)
  assert_false(target.is_parser_healthy())
  assert_eq(phases, [AuthorityAccepted, CommittedTransitionSettled])
  assert_eq(target.get_text(), "xb")
  assert_eq(target.get_version(), source.get_version())
  assert_eq(reads, 0)
}

///|
test "remote exact admission maps scalar effects around astral text to UTF-16" {
  let source = try! @probe.new_test_editor("remote-utf16-effects-source")
  let target = try! @probe.new_test_editor("remote-utf16-effects-target")
  source.set_text("A😀B\r\n")
  ignore(try! target.admit(try! source.export_all()))
  let target_version = target.get_version()
  source.insert_at(3, "x", 1)
  source.apply_text_edit(1, 2, "", 2)
  assert_eq(source.get_text(), "AxB\r\n")
  ignore(try! target.admit(try! source.export_since(target_version)))
  assert_eq(target.get_text(), "AxB\r\n")
  assert_eq((try! target.parser_source()).read_or_abort(), "AxB\r\n")
}

///|
test "remote exact delete clamps the local cursor in UTF-16 coordinates" {
  let source = try! @probe.new_test_editor("remote-utf16-clamp-source")
  let target = try! @probe.new_test_editor("remote-utf16-clamp-target")
  source.set_text("😀x")
  ignore(try! target.admit(try! source.export_all()))
  let target_version = target.get_version()
  target.move_cursor(3)
  source.set_text("😀")

  ignore(try! target.admit(try! source.export_since(target_version)))

  assert_eq(target.get_text(), "😀")
  assert_eq(target.get_cursor(), 2)
}

///|
test "remote admission reads no snapshot for single and multi-op exact batches" {
  let exact_source = try! @probe.new_test_editor(
    "snapshot-detector-exact-source",
  )
  let exact_target = try! @probe.new_test_editor(
    "snapshot-detector-exact-target",
  )
  exact_source.set_text("A")
  let mut exact_reads = 0
  ignore(
    try! exact_target.admit_with_policy_using_snapshot_reader(
      try! exact_source.export_all(),
      None,
      () => {
        exact_reads += 1
        exact_target.get_text()
      },
    ),
  )
  assert_eq(exact_reads, 0)

  let fallback_source = try! @probe.new_test_editor(
    "snapshot-detector-fallback-source",
  )
  let fallback_target = try! @probe.new_test_editor(
    "snapshot-detector-fallback-target",
  )
  fallback_source.set_text("ABCD")
  let mut fallback_reads = 0
  ignore(
    try! fallback_target.admit_with_policy_using_snapshot_reader(
      try! fallback_source.export_all(),
      None,
      () => {
        fallback_reads += 1
        fallback_target.get_text()
      },
    ),
  )
  assert_eq(fallback_reads, 0)
  assert_eq(fallback_target.get_text(), "ABCD")
}

///|
test "exact multi-op admission adjusts peer cursors after an astral prefix" {
  let source = try! @probe.new_test_editor("snapshot-unicode-source")
  let target = try! @probe.new_test_editor("snapshot-unicode-target")
  source.set_text("😀a")
  ignore(try! target.admit(try! source.export_all()))
  let target_version = target.get_version()
  target.interaction.cursor_view.set_cursor("peer", 3, "Peer", "#000000")
  source.set_text("😀Xa")
  source.insert_at(3, "zz", 1001)
  ignore(try! source.delete_at(3, 1002))
  ignore(try! source.delete_at(3, 1003))
  let mut snapshot_reads = 0
  ignore(
    try! target.admit_with_policy_using_snapshot_reader(
      try! source.export_since(target_version),
      None,
      () => {
        snapshot_reads += 1
        target.get_text()
      },
    ),
  )

  assert_eq(snapshot_reads, 0)
  assert_eq(target.get_text(), "😀Xa")
  assert_eq(target.get_peer_cursors().get("peer").unwrap().adjusted_cursor, 4)
}

///|
test "equal replacement retains applied coordinates without replay" {
  let changes = @text_change.ChangeSet::replace(
    old_length=4,
    start=1,
    end=3,
    text="😀",
  )
  assert_true(
    projection_continuation(
      changes,
      base="a😀b",
      expected="a😀b",
      advanced=true,
    ).1
    is SourceUnchanged,
  )
  let editor = @probe.new_test_editor("equal-replacement")
  editor.set_text("a😀b")
  let before = editor.parser_snapshot().read_or_abort()
  let version = editor.get_version()
  let phases = []
  let (accepted, observed) = editor.observe_projection_during(
    p => phases.push(p),
    () => editor.apply_text_edit_exact(1, 2, "😀", 1000),
  )
  assert_true(accepted && observed)
  assert_eq(phases, [
    AuthorityAccepted,
    CommittedTransitionSettled,
    ProjectionMirrorSynchronized,
  ])
  assert_true(editor.get_version() != version)
  assert_eq(editor.parser_snapshot().read_or_abort().revision, before.revision)
  assert_true(editor.undo())
  assert_eq(editor.get_text(), "a😀b")
  assert_eq(editor.parser_snapshot().read_or_abort().revision, before.revision)
}

///|
test "remote source-equal advance retains distinct causal versions" {
  let source = try! @probe.new_test_editor("source-equal-source")
  let target = try! @probe.new_test_editor("source-equal-target")
  source.set_text("transient")
  source.set_text("")
  let message = try! source.export_all()
  let before_version = target.get_version()
  let phases : Array[ProjectionObservationPhase] = []
  let (_, accepted) = target.observe_projection_during(
    phase => phases.push(phase),
    () => target.admit(message),
  )

  assert_true(accepted)
  assert_true(target.get_version() != before_version)
  assert_eq(target.get_text(), "")
  assert_eq(phases, [
    ProjectionObservationPhase::AuthorityAccepted,
    ProjectionObservationPhase::CommittedTransitionSettled,
    ProjectionObservationPhase::ProjectionMirrorSynchronized,
  ])
}

///|
test "projection observer cannot reenter through direct insert" {
  let editor = try! @probe.new_test_editor("direct-insert-reentry")
  editor.set_text("before")
  let mut nested_rejected = false
  let (_, accepted) = editor.observe_projection_during(
    phase => {
      if phase is ProjectionObservationPhase::AuthorityAccepted {
        let nested : Result[Unit, Error] = Ok(editor.insert("nested")) catch {
          error => Err(error)
        }
        nested_rejected = nested is Err(_)
      }
    },
    () => editor.apply_text_edit_exact(0, 6, "after", 0),
  )
  assert_true(accepted)
  assert_true(nested_rejected)
  assert_eq(editor.get_text(), "after")
}

///|
test "exact no-advance emits neither accepted authority nor transition" {
  let editor = try! @probe.new_test_editor("exact-no-advance")
  let phases : Array[ProjectionObservationPhase] = []
  let (applied, accepted) = editor.observe_projection_during(
    phase => phases.push(phase),
    () => editor.apply_text_edit_exact(0, 0, "", 0),
  )
  assert_true(applied)
  assert_false(accepted)
  assert_eq(phases, [])
}

///|
test "facade text edit commits through AuthorityCore" {
  let editor = try! @probe.new_test_editor("authority-owner")
  editor.set_text("before")
  assert_true(editor.apply_text_edit_exact(0, 6, "after", 0))
  assert_eq(editor.authority.get_text(), "after")
  assert_eq(editor.get_text(), editor.authority.get_text())
}

///|
test "detached ProjectionState cannot mutate authority text" {
  let editor = try! @probe.new_test_editor("detached-projection")
  editor.set_text("authority")
  let projection = editor.projection
  projection.set_parser_source("projection-only")
  assert_eq(editor.authority.get_text(), "authority")
  assert_eq(projection.parser.source().read_or_abort(), "projection-only")
}

///|
test "projection-free construction is inert" {
  let free = try! new_projection_free_editor("projection-free", 500)
  assert_true(free.interaction.cursor_subscription is None)
  assert_eq(free.authority.get_text(), "")
}

///|
test "interaction activation rejects a second subscription" {
  let free = try! new_projection_free_editor("activation-once", 500)
  free.interaction.activate_cursor_view()
  let second : Result[Unit, Error] = Ok(free.interaction.activate_cursor_view()) catch {
    error => Err(error)
  }
  assert_true(free.interaction.cursor_subscription is Some(_))
  assert_true(second is Err(_))
}

///|
test "snapshot seed adjusts peer cursors after an astral prefix" {
  let source = try! @probe.new_test_editor("snapshot-unicode-source")
  let target = try! @probe.new_test_editor("snapshot-unicode-target")
  source.set_text("😀a")
  ignore(try! target.admit(try! source.export_all()))
  target.interaction.cursor_view.set_cursor("peer", 3, "Peer", "#000000")

  try! target.settle_snapshot_seed(
    parser_source="😀a",
    coherent_source="😀Xa",
    after=target.get_version(),
    authority_advanced=false,
  )

  assert_eq(target.get_peer_cursors().get("peer").unwrap().adjusted_cursor, 4)
  assert_eq(target.projection.parser.source().read_or_abort(), "😀Xa")
}

///|
test "snapshot seed reseeds a parser whose incremental publication fails" {
  let target = try! @probe.new_parser_failure_test_editor("needs-seed-target")

  let parser = target.projection.parser
  let watch : @reactive.LastGood[Unit, Unit] = parser.keep_last_good(_ => {
    Accept(())
  })
  defer watch.detach()
  let before = parser.current_snapshot()
  let source = @probe.new_test_editor("needs-seed-source")
  source.set_text("remote")
  let transition = admit_unsettled(target, source)
  let mut reads = 0
  ignore(
    target.settle_admission(
      SnapshotRequired,
      before=transition.version_before(),
      after=transition.version_after(),
      read_snapshot=() => {
        reads += 1
        target.get_text()
      },
      read_report=() => transition.report(),
    ),
  )
  assert_eq(reads, 1)
  assert_true(
    parser.edits_between(from=before, to=parser.current_snapshot()) is Lost,
  )

  assert_true(target.is_parser_healthy())
  assert_eq(target.projection.parser.source().read_or_abort(), "remote")
}

///|
fn assert_rejected_span_batch(
  source : String,
  edits : Array[@core.SpanEdit],
) -> Unit raise {
  let editor = @probe.new_test_editor("rejected-spans")
  editor.set_text(source)
  editor.move_cursor(0)
  let prior = @core.IdentityTransform::Wrap(inner=@core.NodeId::from_int(7))
  editor.projection.push_identity_hint(prior)
  let before_version = editor.get_version()
  let before_revision = editor.parser_snapshot().read_or_abort().revision
  let phases : Array[ProjectionObservationPhase] = []
  let failed = try {
    ignore(
      editor.observe_projection_during(phase => phases.push(phase), () => {
        editor.apply_span_edits(edits, MoveCursor(position=2), 0, hint=Opaque)
      }),
    )
    false
  } catch {
    Failure::Failure(_) => true
    other => raise other
  }
  assert_true(failed)
  assert_eq(editor.get_text(), source)
  assert_true(editor.is_parser_healthy())
  assert_eq(editor.get_version(), before_version)
  assert_eq(editor.parser_snapshot().read_or_abort().revision, before_revision)
  assert_eq(editor.parser_source().read_or_abort(), source)
  assert_eq(editor.get_cursor(), 0)
  assert_false(editor.can_undo())
  assert_false(editor.can_redo())
  assert_eq(editor.projection.pending_transforms.val, [prior])
  assert_eq(phases, [])
}

///|
test "malformed span batch rejects before the valid suffix or hint can commit" {
  let malformed = Bytes::from_array([0x00, 0xD8]).to_unchecked_string()
  assert_rejected_span_batch("abc", [
    { start: 3, delete_len: 0, inserted: "!", },
    { start: 0, delete_len: 0, inserted: malformed, },
  ])
}

///|
test "span validation checks each surrogate half before merging adjacent edits" {
  let high = Bytes::from_array([0x3D, 0xD8]).to_unchecked_string()
  let low = Bytes::from_array([0x00, 0xDE]).to_unchecked_string()
  assert_rejected_span_batch("ab", [
    { start: 0, delete_len: 1, inserted: high, },
    { start: 1, delete_len: 1, inserted: low, },
  ])
}

///|
test "span validation rejects overlap and insertions colliding after snapping" {
  assert_rejected_span_batch("abc", [
    { start: 1, delete_len: 2, inserted: "y", },
    { start: 0, delete_len: 2, inserted: "x", },
  ])
  assert_rejected_span_batch("a\u{301}b", [
    { start: 0, delete_len: 0, inserted: "x", },
    { start: 1, delete_len: 0, inserted: "y", },
  ])
  assert_rejected_span_batch("a\u{301}b", [
    { start: 0, delete_len: 1, inserted: "x", },
    { start: 1, delete_len: 1, inserted: "y", },
  ])
}

///|
test "span boundaries are resolved before a neighboring combining insertion" {
  let editor = @probe.new_test_editor("span-base")
  editor.set_text("ab")
  editor.apply_span_edits(
    [
      { start: 1, delete_len: 0, inserted: "\u{301}", },
      { start: 0, delete_len: 1, inserted: "x", },
    ],
    MoveCursor(position=2),
    1000,
  )
  assert_eq(editor.get_text(), "x\u{301}b")
  assert_eq(editor.parser_source().read_or_abort(), "x\u{301}b")
  assert_eq(editor.get_cursor(), 2)
  assert_true(editor.undo())
  assert_eq(editor.get_text(), "ab")
  assert_true(editor.redo())
  assert_eq(editor.get_text(), "x\u{301}b")
}

///|
test "same-offset insertion precedes replacement in either input order" {
  let insertion : @core.SpanEdit = { start: 1, delete_len: 0, inserted: "X", }
  let replacement : @core.SpanEdit = { start: 1, delete_len: 1, inserted: "Y", }
  for edits in [[insertion, replacement], [replacement, insertion]] {
    let editor = @probe.new_test_editor("span-tie")
    editor.set_text("abc")
    editor.move_cursor(1)
    editor.apply_span_edits(edits, RestoreCursor, 1000)
    assert_eq(editor.get_text(), "aXYc")
    assert_eq(editor.parser_source().read_or_abort(), "aXYc")
    assert_eq(editor.get_cursor(), 1)
  }
}

///|
test "splice planning rejects invalid exact endpoints and expands snapped ranges" {
  assert_eq(plan_splice("a😀b", 2, 0, "", ExactBoundaries), None)
  assert_eq(plan_splice("a😀b", 1, 2147483647, "", ExactBoundaries), None)
  assert_eq(
    plan_splice("a😀b", 2, 0, "x", SnapToGrapheme),
    Some({ start: 1, end: 1, text: "x", }),
  )
  assert_eq(
    plan_splice("e\u{301}z", 1, 1, "", SnapToGrapheme),
    Some({ start: 0, end: 2, text: "", }),
  )
  assert_eq(plan_splice("e\u{301}z", 1, 1, "", ExactBoundaries), None)
}

///|
test "cursor deletion selects one cluster in either direction" {
  assert_eq(
    plan_cursor_delete("a😀b", 3, Backward),
    Some({ start: 1, end: 3, text: "", }),
  )
  assert_eq(
    plan_cursor_delete("a😀b", 2, Forward),
    Some({ start: 1, end: 3, text: "", }),
  )
  assert_eq(plan_cursor_delete("a😀b", 0, Backward), None)
  assert_eq(plan_cursor_delete("a😀b", 4, Forward), None)
}

///|
/// Stop between real admission and settlement to exercise publication and
/// report combinations that cannot be constructed through EGW's public API.
fn admit_unsettled(
  target : SyncEditor[@probe.TestExpr],
  source : SyncEditor[@probe.TestExpr],
) -> @text.TextSyncTransition raise {
  target.authority.session.apply_transition(source.export_all())
}

///|
test "exact progress settles before a report error without a snapshot" {
  let source = @probe.new_test_editor("progress-source")
  let target = @probe.new_test_editor("progress-target")
  source.set_text("accepted")
  let transition = admit_unsettled(target, source)
  guard transition.publication() is Exact(_) else { fail("expected Exact") }
  let mut reads = 0
  let phases : Array[ProjectionObservationPhase] = []
  let failed = try {
    ignore(
      target.observe_projection_during(phase => phases.push(phase), () => {
        target.settle_admission(
          transition.publication(),
          before=transition.version_before(),
          after=transition.version_after(),
          read_snapshot=() => {
            reads += 1
            target.get_text()
          },
          read_report=() => raise @text.TextError::VersionNotFound,
        )
      }),
    )
    false
  } catch {
    @text.TextError::VersionNotFound => true
    other => raise other
  }
  assert_true(failed)
  assert_eq(reads, 0)
  assert_eq(phases, [
    AuthorityAccepted,
    CommittedTransitionSettled,
    ProjectionMirrorSynchronized,
  ])
  assert_eq(target.get_version(), source.get_version())
  assert_eq(target.parser_source().read_or_abort(), "accepted")
  assert_true(target.is_parser_healthy())
  assert_eq(target.admit(source.export_all()).applied_operations(), 0)
}

///|
test "unavailable publication takes precedence and preserves export" {
  let source = @probe.new_test_editor("unavailable-source")
  let target = @probe.new_test_editor("unavailable-target")
  source.set_text("accepted")
  let transition = admit_unsettled(target, source)
  let phases : Array[ProjectionObservationPhase] = []
  let failed = try {
    ignore(
      target.observe_projection_during(phase => phases.push(phase), () => {
        target.settle_admission(
          Unavailable(@text.TextError::ProjectionRecoveryRequired),
          before=transition.version_before(),
          after=transition.version_after(),
          read_snapshot=() => fail("unavailable publication read a snapshot"),
          read_report=() => raise @text.TextError::VersionNotFound,
        )
      }),
    )
    false
  } catch {
    @text.TextError::ProjectionRecoveryRequired => true
    other => raise other
  }
  assert_true(failed)
  assert_false(target.is_parser_healthy())
  assert_eq(phases, [AuthorityAccepted, CommittedTransitionSettled])
  assert_eq(target.get_version(), source.get_version())
  let replay = @probe.new_test_editor("unavailable-replay")
  replay.apply_sync(target.export_all())
  assert_eq(replay.get_text(), "accepted")
  assert_eq(replay.get_version(), source.get_version())
}

///|
test "span planning keeps disjoint base offsets and normalizes a shared start" {
  let spans : Array[@core.SpanEdit] = [
    { start: 3, delete_len: 1, inserted: "Z", },
    { start: 0, delete_len: 2, inserted: "Y", },
    { start: 1, delete_len: 0, inserted: "X", },
  ]
  let (changes, _) = plan_span_changes("a\u{301}bc", spans[:])
  assert_eq(changes.iter().collect(), [
    { start: 0, end: 2, text: "XY", },
    { start: 3, end: 4, text: "Z", },
  ])
  assert_eq(spans[0].start, 3)
  assert_eq(spans[2].start, 1)
}

///|
test "span batches reject invalid coordinates before snapping" {
  for
    (start, delete_len) in [
      (-1, 0),
      (0, -1),
      (4, 0),
      (3, 1),
      (1, 3),
      (1, 2147483647),
    ] {
    assert_rejected_span_batch("abc", [
      { start: 2, delete_len: 0, inserted: "!", },
      { start, delete_len, inserted: "x", },
    ])
  }
}

///|
test "positional edits and cursor commands share UTF-16 grapheme bounds" {
  let editor = @probe.new_test_editor("utf16")
  editor.set_text("a😀b")
  assert_false(editor.apply_text_edit_exact(2, 0, "x", 0))
  editor.insert_at(4, "!", 0)
  assert_eq(editor.get_text(), "a😀b!")
  assert_eq(editor.get_cursor(), 4)
  assert_true(editor.delete_at(3, 1000))
  assert_eq(editor.get_text(), "a😀!")
  editor.move_cursor(3)
  assert_true(editor.backspace())
  assert_eq(editor.get_text(), "a!")
  assert_eq(editor.get_cursor(), 1)
  editor.set_text("a😀b")
  editor.apply_text_edit(2, 0, "x", 2000)
  assert_eq(editor.get_text(), "ax😀b")
  editor.set_text("e\u{301}x")
  assert_false(editor.apply_text_edit_exact(1, 0, "", 3000))
  editor.apply_text_edit(1, 1, "", 3000)
  assert_eq(editor.get_text(), "x")
}

///|
test "ordered changes retain affinity that composition loses" {
  let insert = @text_change.ChangeSet::insert(old_length=1, at=0, text="x")
  let replace = @text_change.ChangeSet::replace(
    old_length=2,
    start=1,
    end=2,
    text="y",
  )
  let composed = insert.compose(replace)
  assert_eq(replace.apply(insert.apply("a")), "xy")
  assert_eq(composed.apply("a"), "xy")
  assert_eq(
    replace.project_offset(insert.project_offset(0, bias=After), bias=After),
    1,
  )
  assert_eq(composed.project_offset(0, bias=After), 0)
}

///|
test "peers retain start affinity and both selection ends follow disjoint changes" {
  let editor = @probe.new_test_editor("selection")
  editor.set_text("abcd")
  editor.interaction.cursor_view.set_cursor(
    "peer",
    0,
    "P",
    "#000000",
    selection=Some((1, 3)),
  )
  editor.apply_span_edits(
    [
      { start: 0, delete_len: 0, inserted: "XX", },
      { start: 2, delete_len: 2, inserted: "Y", },
    ],
    RestoreCursor,
    100,
  )
  let peer = editor.get_peer_cursors().get("peer").unwrap()
  assert_eq(peer.adjusted_cursor, 0)
  assert_eq(peer.selection, Some((3, 5)))
}

///|
test "invalidation without history advance quarantines but retains export" {
  let editor = @probe.new_test_editor("invalidated")
  editor.set_text("base")
  let base = editor.begin_edit()
  let rejected = try {
    ignore(
      editor.settle_applied_update(
        base,
        Invalidated(Unavailable),
        Preserve,
        Taint,
        Unrecorded,
      ),
    )
    false
  } catch {
    _ => true
  }
  assert_true(rejected)
  assert_false(editor.is_parser_healthy())
  assert_eq(editor.get_version(), base.version)
  let replacement = @probe.new_test_editor("new-host")
  replacement.apply_sync(editor.export_all())
  assert_eq(replacement.get_text(), "base")
  assert_false(replacement.can_undo())
  assert_true(replacement.identity() != editor.identity())
}

///|
test "equal replacement cannot mask a divergent mirror of the same length" {
  let editor = @probe.new_test_editor("divergent-equal")
  editor.set_text("ab")
  let before = editor.get_version()
  editor.projection.parser.replace_source("ax")
  let failed = try {
    ignore(editor.apply_text_edit_exact(1, 1, "b", 1000))
    false
  } catch {
    _ => true
  }
  assert_true(failed)
  assert_false(editor.is_parser_healthy())
  assert_true(editor.get_version() != before)
  assert_eq(editor.get_text(), "ab")
}

///|
test "two inserts settle in one runtime batch" {
  let editor = @probe.new_test_editor("batch-writer")
  let before = editor.get_version()
  let revision = editor.diagnostic_publication_source_revision()
  assert_eq(revision.read_or_abort().version, before)
  editor
  .parser_runtime()
  .batch(() => {
    editor.insert("a")
    editor.insert("b")
  })
  assert_true(editor.is_parser_healthy())
  assert_eq(editor.get_text(), "ab")
  assert_eq(editor.parser_source().read_or_abort(), "ab")
  let peer = @probe.new_test_editor("batch-reader")
  peer.apply_sync(editor.export_all())
  assert_eq(peer.get_text(), "ab")
  assert_true(editor.get_version() != before)
  assert_eq(editor.get_version(), peer.get_version())
  assert_eq(revision.read_or_abort().version, peer.get_version())
}

///|
test "batched admission replays on the latest parser source" {
  let source = @probe.new_test_editor("batched-source")
  let target = @probe.new_test_editor("batched-target")
  source.insert("a")
  let first = source.export_all()
  let cut = source.get_version()
  source.insert("b")
  let second = source.export_since(cut)
  target
  .parser_runtime()
  .batch(() => {
    target.apply_sync(first)
    target.apply_sync(second)
  })
  assert_true(target.is_parser_healthy())
  assert_eq(target.get_version(), source.get_version())
  assert_eq(target.get_text(), "ab")
  assert_eq(target.parser_source().read_or_abort(), "ab")
}

///|
test "settlement observer can reposition the splice caret" {
  let editor = @probe.new_test_editor("splice-caret")
  editor.set_text("abc")
  let mut settled_caret = -1
  let (applied, accepted) = editor.observe_projection_during(
    phase => {
      if phase is CommittedTransitionSettled {
        settled_caret = editor.get_cursor()
        try! editor.move_cursor(0)
      }
    },
    () => editor.apply_text_edit_exact(1, 0, "x", 1000),
  )
  assert_true(applied && accepted)
  assert_eq(editor.get_text(), "axbc")
  assert_eq(editor.get_cursor(), 0)
  assert_eq(settled_caret, 2)
}

///|
test "acceptance cannot substitute the remote replay base" {
  let source = @probe.new_test_editor("accept-base-source")
  let target = @probe.new_test_editor("accept-base-target")
  source.set_text("ab")
  target.apply_sync(source.export_all())
  let base = target.get_version()
  assert_true(source.apply_text_edit_exact(0, 1, "x", 0))
  let incoming = source.export_since(base)
  let phases : Array[ProjectionObservationPhase] = []
  let mut reads = 0
  let mut rejected = false
  let runtime = target.parser_runtime()
  runtime.batch(() => {
    ignore(
      target.observe_projection_during(
        phase => {
          phases.push(phase)
          if phase is AuthorityAccepted {
            target.projection.set_parser_source("ay")
          }
        },
        () => {
          target.admit_with_policy_using_snapshot_reader(incoming, None, () => {
            reads += 1
            target.get_text()
          })
        },
      ),
    ) catch {
      Failure::Failure(_) => rejected = true
      error => raise error
    }
  })
  assert_eq(reads, 0)
  assert_true(rejected)
  assert_false(target.is_parser_healthy())
  assert_eq(target.get_text(), "xb")
  assert_eq(target.get_version(), source.get_version())
  assert_eq(phases, [AuthorityAccepted, CommittedTransitionSettled])
}

///|
test "runtime listener cannot substitute the remote replay base" {
  for (replacement, expected) in [("x", "xb"), ("a", "ab")] {
    let source = @probe.new_test_editor("listener-source")
    let target = @probe.new_test_editor("listener-target")
    source.set_text("ab")
    target.apply_sync(source.export_all())
    let before = target.get_version()
    assert_true(source.apply_text_edit_exact(0, 1, replacement, 0))
    let incoming = source.export_since(before)
    let runtime = target.parser_runtime()
    let mut fired = false
    let listener = runtime.add_on_change_listener(() => {
      if !fired {
        fired = true
        target.projection.set_parser_source("ay")
      }
    })
    defer runtime.remove_on_change_listener(listener)
    let mut reads = 0
    let rejected = try {
      ignore(
        target.admit_with_policy_using_snapshot_reader(incoming, None, () => {
          reads += 1
          target.get_text()
        }),
      )
      false
    } catch {
      Failure::Failure(_) => true
      error => raise error
    }
    assert_true(fired)
    assert_eq(reads, 0)
    assert_eq(target.get_text(), expected)
    assert_eq(target.get_version(), source.get_version())
    assert_true(rejected)
    assert_false(target.is_parser_healthy())
    assert_eq(target.projection.parser.current_snapshot().source, "ay")
  }
}

///|
test "remote replay requires the last settled parser revision" {
  let source = @probe.new_test_editor("revision-source")
  let target = @probe.new_test_editor("revision-target")
  source.set_text("ab")
  target.apply_sync(source.export_all())
  target.projection.set_parser_source("ay")
  assert_true(source.apply_text_edit_exact(0, 1, "x", 0))
  let rejected = try {
    target.apply_sync(source.export_all())
    false
  } catch {
    Failure::Failure(_) => true
    error => raise error
  }
  assert_true(rejected)
  assert_false(target.is_parser_healthy())
  assert_eq(target.get_text(), "xb")
  assert_eq(target.get_version(), source.get_version())
}

///|
test "rolled back admission quarantines before retry" {
  let source = @probe.new_test_editor("rollback-source")
  let target = @probe.new_test_editor("rollback-target")
  source.insert("a")
  let message = source.export_all()
  let runtime = target.parser_runtime()
  let before = target.get_version()
  let revision = target.diagnostic_publication_source_revision()
  runtime.batch(() => {
    target.apply_sync(message)
    fail("host rollback")
  }) catch {
    Failure::Failure(detail) => assert_true(detail.has_suffix("host rollback"))
    error => raise error
  }
  assert_eq(target.get_text(), "a")
  assert_eq(target.get_version(), source.get_version())
  assert_eq(revision.read_or_abort().version, before)
  assert_false(target.is_parser_healthy())
  let rejected = try {
    target.apply_sync(message)
    false
  } catch {
    Failure::Failure(_) => true
    error => raise error
  }
  assert_true(rejected)
  let fresh = @probe.new_test_editor("rollback-replay")
  fresh.apply_sync(target.export_all())
  assert_eq(fresh.parser_source().read_or_abort(), "a")
  assert_eq(fresh.get_version(), source.get_version())

  // Rolling back an empty delivery has no publication to invalidate.
  let fresh_runtime = fresh.parser_runtime()
  fresh_runtime.batch(() => {
    fresh.apply_sync(message)
    fail("duplicate rollback")
  }) catch {
    Failure::Failure(detail) =>
      assert_true(detail.has_suffix("duplicate rollback"))
    error => raise error
  }
  assert_true(fresh.is_parser_healthy())
  assert_eq(fresh.parser_source().read_or_abort(), "a")
}

///|
fn remote_caret_trace(seed~ : Bool) -> Array[Int32] raise {
  let source = @probe.new_test_editor("caret-source")
  let target = @probe.new_test_editor("caret-target")
  source.set_text("ab")
  target.apply_sync(source.export_all())
  target.move_cursor(2)
  assert_true(source.apply_text_edit_exact(1, 1, "", 0))
  let message = source.export_since(target.get_version())
  let phases : Array[ProjectionObservationPhase] = []
  let cursors = []
  ignore(
    target.observe_projection_during(
      phase => {
        phases.push(phase)
        cursors.push(target.get_cursor())
      },
      () => {
        if seed {
          let transition = target.authority.session.apply_transition(message)
          target.settle_admission(
            SnapshotRequired,
            before=transition.version_before(),
            after=transition.version_after(),
            read_snapshot=() => target.get_text(),
            read_report=() => transition.report(),
          )
        } else {
          target.admit(message)
        }
      },
    ),
  )
  assert_eq(phases, [
    AuthorityAccepted,
    CommittedTransitionSettled,
    ProjectionMirrorSynchronized,
  ])
  assert_eq(target.get_text(), "a")
  cursors
}

///|
test "remote Exact clamps after settlement" {
  assert_eq(remote_caret_trace(seed=false), [2, 2, 1])
}

///|
test "remote seed clamps after settlement" {
  assert_eq(remote_caret_trace(seed=true), [2, 2, 1])
}

///|
test "an unexpected rejection keeps its engine cause" {
  let editor = try! @probe.new_test_editor("rejection-cause")
  let base = editor.begin_edit()
  let outcome : @text.Edit = Rejected(
    Engine(@text.TextError::Internal(detail="lost item 12")),
  )
  let detail = try {
    ignore(
      editor.settle_applied_update(base, outcome, Preserve, Taint, Unrecorded),
    )
    fail("unexpected rejection settled")
  } catch {
    Failure(detail) => detail
  }
  assert_true(detail.contains("Internal error: lost item 12"))
  assert_true(editor.is_parser_healthy())
}

///|
test "quarantine keeps the cause of an invalidating edit error" {
  let editor = try! @probe.new_test_editor("quarantine-cause")
  let failure = editor.quarantine_projection_failure(
    @text.EditError::Engine(@text.TextError::InvalidPosition(pos=7, len=3)),
  )
  guard failure is Failure(detail) else { fail("expected a Failure") }
  assert_true(
    detail.contains("Invalid position: 7 is out of bounds for text of length 3"),
  )
  assert_true(!editor.is_parser_healthy())
}
