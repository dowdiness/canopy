///|
fn test_diagnostic_fix(
  source_id : @diagnostic.SourceId,
  title : String,
  start : Int32,
  end : Int32,
  replacement : String,
) -> @diagnostic.DiagnosticFix {
  try! @diagnostic.DiagnosticFix(
    source_id,
    title~,
    applicability=@diagnostic.FixApplicability::Always,
    edits=[
      @diagnostic.TextReplacement(
        try! @diagnostic.TextRange::from_offsets(start, end),
        replacement,
      ),
    ],
  )
}

///|
fn test_diagnostic(
  source_id : @diagnostic.SourceId,
  fixes : Array[@diagnostic.DiagnosticFix],
) -> @diagnostic.Diagnostic {
  @diagnostic.Diagnostic(
    origin=@diagnostic.DiagnosticOrigin("parser"),
    severity=@diagnostic.DiagnosticSeverity::Error,
    code=@diagnostic.DiagnosticCode("test.fix"),
    message="replace source",
    labels=[
      @diagnostic.DiagnosticLabel(
        @diagnostic.LabelStyle::Primary,
        @diagnostic.SourceSpan(
          source_id,
          try! @diagnostic.TextRange::from_offsets(1, 2),
        ),
        message="replace this range",
      ),
    ],
    notes=["apply the suggested edit"],
    fixes~,
  )
}

///|
test "diagnostic fix publication renders source and applies exactly once" {
  let editor = try! @probe.new_test_editor("diagnostic-fix-current")
  editor.set_text_and_record("abcd", 100)
  let source_id = editor.parser_source_id()
  let state = ViewUpdateState::ViewUpdateState()
  let rows = state.publish_diagnostics(
    editor,
    @loom.DiagnosticSet([
      test_diagnostic(source_id, [
        test_diagnostic_fix(source_id, "replace bc", 1, 3, "X"),
      ]),
    ]),
  )
  guard rows is [row] else { fail("expected one diagnostic row") }
  inspect(row.message.contains("<input>"), content="true")
  guard (row.snapshot_id, row.diagnostic_id, row.fixes)
    is (Some(snapshot_id), Some(diagnostic_id), [fix]) else {
    fail("expected one registered fix")
  }
  inspect(fix.id, content="0")
  inspect(fix.title, content="replace bc")
  inspect(fix.applicability, content="always")
  let phases : Array[ProjectionObservationPhase] = []
  let (applied, accepted) = editor.observe_projection_during(
    phase => phases.push(phase),
    () => {
      state.apply_diagnostic_fix(
        editor,
        snapshot_id~,
        diagnostic_id~,
        fix_id=fix.id,
        timestamp_ms=101,
      )
    },
  )
  assert_true(applied)
  assert_true(accepted)
  assert_eq(phases, [
    ProjectionObservationPhase::AuthorityAccepted,
    ProjectionObservationPhase::CommittedTransitionSettled,
    ProjectionObservationPhase::ProjectionMirrorSynchronized,
  ])
  inspect(editor.get_text(), content="aXd")
  inspect(
    state.apply_diagnostic_fix(
      editor,
      snapshot_id~,
      diagnostic_id~,
      fix_id=fix.id,
      timestamp_ms=102,
    ),
    content="false",
  )
  inspect(editor.get_text(), content="aXd")
}

///|
test "diagnostic fix registry rejects stale version and unknown opaque ids" {
  let editor = try! @probe.new_test_editor("diagnostic-fix-stale")
  editor.set_text_and_record("abcd", 100)
  let source_id = editor.parser_source_id()
  let state = ViewUpdateState::ViewUpdateState()
  let rows = state.publish_diagnostics(
    editor,
    @loom.DiagnosticSet([
      test_diagnostic(source_id, [
        test_diagnostic_fix(source_id, "replace b", 1, 2, "X"),
      ]),
    ]),
  )
  guard rows is [row] else { fail("expected one diagnostic row") }
  let snapshot_id = row.snapshot_id.unwrap()
  let diagnostic_id = row.diagnostic_id.unwrap()
  inspect(
    state.apply_diagnostic_fix(
      editor,
      snapshot_id=snapshot_id + 1,
      diagnostic_id~,
      fix_id=0,
      timestamp_ms=101,
    ),
    content="false",
  )
  inspect(
    state.apply_diagnostic_fix(
      editor,
      snapshot_id~,
      diagnostic_id=diagnostic_id + 1,
      fix_id=0,
      timestamp_ms=101,
    ),
    content="false",
  )
  inspect(
    state.apply_diagnostic_fix(
      editor,
      snapshot_id~,
      diagnostic_id~,
      fix_id=1,
      timestamp_ms=101,
    ),
    content="false",
  )
  editor.insert_at(0, "!", 102)
  inspect(
    state.apply_diagnostic_fix(
      editor,
      snapshot_id~,
      diagnostic_id~,
      fix_id=0,
      timestamp_ms=103,
    ),
    content="false",
  )
  inspect(editor.get_text(), content="!abcd")
}

///|
test "diagnostic fix selection preserves candidate order" {
  let editor = try! @probe.new_test_editor("diagnostic-fix-candidates")
  editor.set_text_and_record("abcd", 100)
  let source_id = editor.parser_source_id()
  let state = ViewUpdateState::ViewUpdateState()
  let rows = state.publish_diagnostics(
    editor,
    @loom.DiagnosticSet([
      test_diagnostic(source_id, [
        test_diagnostic_fix(source_id, "choose X", 1, 2, "X"),
        test_diagnostic_fix(source_id, "choose Y", 1, 2, "Y"),
      ]),
    ]),
  )
  guard rows is [row] else { fail("expected one diagnostic row") }
  guard row.fixes is [first, second] else { fail("expected two fixes") }
  inspect(first.id, content="0")
  inspect(first.title, content="choose X")
  inspect(second.id, content="1")
  inspect(second.title, content="choose Y")
  inspect(
    state.apply_diagnostic_fix(
      editor,
      snapshot_id=row.snapshot_id.unwrap(),
      diagnostic_id=row.diagnostic_id.unwrap(),
      fix_id=second.id,
      timestamp_ms=101,
    ),
    content="true",
  )
  inspect(editor.get_text(), content="aYcd")
}

///|
test "multi-edit diagnostic fix is one isolated undo group" {
  let editor = try! @probe.new_test_editor(
    "diagnostic-fix-undo",
    capture_timeout_ms=500,
  )
  editor.set_text_and_record("abcd", 100)
  let source_id = editor.parser_source_id()
  let fix = try! @diagnostic.DiagnosticFix(
    source_id,
    title="replace endpoints",
    applicability=@diagnostic.FixApplicability::Always,
    edits=[
      @diagnostic.TextReplacement(
        try! @diagnostic.TextRange::from_offsets(0, 1),
        "X",
      ),
      @diagnostic.TextReplacement(
        try! @diagnostic.TextRange::from_offsets(3, 4),
        "Z",
      ),
    ],
  )
  let state = ViewUpdateState::ViewUpdateState()
  let rows = state.publish_diagnostics(
    editor,
    @loom.DiagnosticSet([test_diagnostic(source_id, [fix])]),
  )
  guard rows is [row] else { fail("expected one diagnostic row") }
  let parser = editor.projection.parser
  let watch : @reactive.LastGood[Unit, Unit] = parser.keep_last_good(_ => {
    Accept(())
  })
  defer watch.detach()
  let before = parser.current_snapshot()
  inspect(
    state.apply_diagnostic_fix(
      editor,
      snapshot_id=row.snapshot_id.unwrap(),
      diagnostic_id=row.diagnostic_id.unwrap(),
      fix_id=0,
      timestamp_ms=101,
    ),
    content="true",
  )
  let after = parser.current_snapshot()
  assert_eq(after.revision, before.revision + 1)
  assert_eq(after.source, "XbcZ")
  guard parser.edits_between(from=before, to=after) is Recorded([applied]) else {
    fail("missing fix replay")
  }
  assert_eq(applied.iter().collect(), [
    { start: 0, end: 1, text: "X", },
    { start: 3, end: 4, text: "Z", },
  ])
  let fresh = @probe.new_test_editor("diagnostic-fresh")
  fresh.set_text("XbcZ")
  assert_eq(@probe.get_test_ast(editor), @probe.get_test_ast(fresh))
  assert_eq(
    editor.parser_syntax_tree().read_or_abort(),
    fresh.parser_syntax_tree().read_or_abort(),
  )
  assert_eq(
    editor.parser_diagnostics().read_or_abort(),
    fresh.parser_diagnostics().read_or_abort(),
  )
  editor.insert_at(4, "!", 102)
  inspect(editor.get_text(), content="XbcZ!")
  inspect(editor.undo(), content="true")
  inspect(editor.get_text(), content="XbcZ")
  let restored = parser.current_snapshot()
  assert_true(editor.undo())
  let undone = parser.current_snapshot()
  assert_eq(undone.revision, restored.revision + 1)
  assert_eq(undone.source, "abcd")
  guard parser.edits_between(from=restored, to=undone) is Recorded([inverse]) else {
    fail("missing fix undo replay")
  }
  assert_eq(inverse.iter().collect(), [
    { start: 0, end: 1, text: "a", },
    { start: 3, end: 4, text: "d", },
  ])
  assert_true(editor.redo())
  let redone = parser.current_snapshot()
  assert_eq(redone.revision, undone.revision + 1)
  assert_eq(redone.source, "XbcZ")
  guard parser.edits_between(from=undone, to=redone) is Recorded([forward]) else {
    fail("missing fix redo replay")
  }
  assert_eq(forward.iter().collect(), [
    { start: 0, end: 1, text: "X", },
    { start: 3, end: 4, text: "Z", },
  ])
  assert_true(editor.undo())
  assert_true(editor.undo())
  inspect(editor.get_text(), content="")
}

///|
test "foreign-source fixes are not registered as current-source actions" {
  let editor = try! @probe.new_test_editor("diagnostic-fix-foreign")
  editor.set_text("abcd")
  let source_id = editor.parser_source_id()
  let other_source = @diagnostic.SourceId("other-source")
  let state = ViewUpdateState::ViewUpdateState()
  let rows = state.publish_diagnostics(
    editor,
    @loom.DiagnosticSet([
      test_diagnostic(source_id, [
        test_diagnostic_fix(other_source, "foreign", 1, 2, "X"),
      ]),
    ]),
  )
  guard rows is [row] else { fail("expected one diagnostic row") }
  @debug.assert_eq(row.snapshot_id, None)
  @debug.assert_eq(row.diagnostic_id, None)
  inspect(row.fixes.length(), content="0")
}
