// Whitebox tests for the structural-edit identity hint channel.
//
// Invariants verified here:

//   T2: raw-text edits push Opaque taint when pending_transforms is non-empty
//   T4: hints start empty; each structural op appends one hint

///|
test "pending_transforms starts empty" {
  let editor = try! @probe.new_test_editor("test")
  inspect(editor.projection.pending_transforms.val.is_empty(), content="true")
}

///|
test "apply_span_edits with Wrap hint pushes hint" {
  let editor = try! @probe.new_test_editor("test")
  editor.set_text("a")
  let inner_id = @core.NodeId::from_int(42)
  let edits : Array[@core.SpanEdit] = [
    { start: 0, delete_len: 0, inserted: "x(", },
    { start: 1, delete_len: 0, inserted: ")", },
  ]
  editor.apply_span_edits(
    edits,
    @core.FocusHint::RestoreCursor,
    0,
    hint=@core.IdentityTransform::Wrap(inner=inner_id),
  )
  assert_eq(editor.get_text(), "x(a)")
  inspect(editor.projection.pending_transforms.val.length(), content="1")
  let stored = editor.projection.pending_transforms.val[0]
  inspect(stored is @core.IdentityTransform::Wrap(inner=_), content="true")
  match stored {
    @core.IdentityTransform::Wrap(inner=id) =>
      inspect(id == inner_id, content="true")
    _ => fail("expected Wrap")
  }
}

///|
test "apply_span_edits without hint leaves pending_transforms unchanged" {
  let editor = try! @probe.new_test_editor("test")
  editor.set_text("a")
  let edits : Array[@core.SpanEdit] = [
    { start: 0, delete_len: 0, inserted: "x", },
  ]
  editor.apply_span_edits(edits, @core.FocusHint::RestoreCursor, 0)
  inspect(editor.projection.pending_transforms.val.is_empty(), content="true")
}

///|
test "apply_span_edits with empty edits does not push hint (T4)" {
  let editor = try! @probe.new_test_editor("test")
  let fake_id = @core.NodeId::from_int(7)
  let edits : Array[@core.SpanEdit] = []
  editor.apply_span_edits(
    edits,
    @core.FocusHint::RestoreCursor,
    0,
    hint=@core.IdentityTransform::Wrap(inner=fake_id),
  )
  inspect(editor.projection.pending_transforms.val.is_empty(), content="true")
}

///|
test "apply_span_edits with net-no-op edits does not push hint (T4)" {
  // A non-empty span batch that replaces text with itself produces no text
  // change, so the transition settles as SourceUnchanged without triggering
  // a reparse. The hint must not be queued — otherwise it becomes stale and
  // corrupts the next structural op's hint map.
  let editor = try! @probe.new_test_editor("test")
  editor.set_text("x")
  let replace_id = @core.NodeId::from_int(5)
  let edits : Array[@core.SpanEdit] = [
    { start: 0, delete_len: 1, inserted: "x", },
  ]
  editor.apply_span_edits(
    edits,
    @core.FocusHint::RestoreCursor,
    0,
    hint=@core.IdentityTransform::Replace(old=replace_id),
  )
  inspect(editor.projection.pending_transforms.val.is_empty(), content="true")
}

///|
test "T2: set_text taints if pending_transforms non-empty" {
  let editor = try! @probe.new_test_editor("test")
  let fake_id = @core.NodeId::from_int(1)
  editor.projection.pending_transforms.val.push(
    @core.IdentityTransform::Wrap(inner=fake_id),
  )
  editor.set_text("hello")
  inspect(editor.projection.pending_transforms.val.length(), content="2")
  inspect(
    editor.projection.pending_transforms.val[1]
    is @core.IdentityTransform::Opaque,
    content="true",
  )
}

///|
test "T2: set_text does NOT taint when pending_transforms empty" {
  let editor = try! @probe.new_test_editor("test")
  editor.set_text("hello")
  inspect(editor.projection.pending_transforms.val.is_empty(), content="true")
}

///|
test "T2: insert taints if pending_transforms non-empty" {
  let editor = try! @probe.new_test_editor("test")
  let fake_id = @core.NodeId::from_int(2)
  editor.projection.pending_transforms.val.push(
    @core.IdentityTransform::Wrap(inner=fake_id),
  )
  editor.insert("x") catch {
    _ => ()
  }
  inspect(editor.projection.pending_transforms.val.length(), content="2")
  inspect(
    editor.projection.pending_transforms.val[1]
    is @core.IdentityTransform::Opaque,
    content="true",
  )
}

///|
test "multiple structural hints accumulate in order" {
  let editor = try! @probe.new_test_editor("test")
  editor.set_text("ab")
  let id1 = @core.NodeId::from_int(10)
  let id2 = @core.NodeId::from_int(20)
  let id3 = @core.NodeId::from_int(30)
  let edits1 : Array[@core.SpanEdit] = [
    { start: 0, delete_len: 0, inserted: "w(", },
  ]
  let edits2 : Array[@core.SpanEdit] = [
    { start: 4, delete_len: 0, inserted: ")", },
  ]
  editor.apply_span_edits(
    edits1,
    @core.FocusHint::RestoreCursor,
    0,
    hint=@core.IdentityTransform::Wrap(inner=id1),
  )
  editor.apply_span_edits(
    edits2,
    @core.FocusHint::RestoreCursor,
    0,
    hint=@core.IdentityTransform::Unwrap(wrapper=id2, keep=id3),
  )
  inspect(editor.projection.pending_transforms.val.length(), content="2")
  inspect(
    editor.projection.pending_transforms.val[0]
    is @core.IdentityTransform::Wrap(inner=_),
    content="true",
  )
  inspect(
    editor.projection.pending_transforms.val[1]
    is @core.IdentityTransform::Unwrap(wrapper=_, keep=_),
    content="true",
  )
}

///|
test "invalidate_pending_identity_hints taints only a non-empty queue" {
  let editor = try! @probe.new_test_editor("test")
  editor.invalidate_pending_identity_hints()
  inspect(editor.projection.pending_transforms.val.is_empty(), content="true")
  editor.projection.pending_transforms.val.push(
    @core.IdentityTransform::Wrap(inner=@core.NodeId::from_int(40)),
  )
  editor.invalidate_pending_identity_hints()
  inspect(editor.projection.pending_transforms.val.length(), content="2")
  inspect(
    editor.projection.pending_transforms.val[0]
    is @core.IdentityTransform::Wrap(inner=_),
    content="true",
  )
  inspect(
    editor.projection.pending_transforms.val[1]
    is @core.IdentityTransform::Opaque,
    content="true",
  )
}

///|
test "move_node taints only on resolved ids (Finding 3: Move is not identity-preserving)" {
  let editor = try! @probe.new_test_editor("test")
  editor.set_text("f(x) y")
  let _ = editor.get_proj_node() // force first parse
  let fake_id = @core.NodeId::from_int(5)
  // Simulate a pending Wrap op from a prior structural edit
  editor.projection.pending_transforms.val.push(
    @core.IdentityTransform::Wrap(inner=fake_id),
  )
  // Unknown ids fail resolution BEFORE taint_pending_transforms: the pending
  // Wrap survives. (ADR 2026-08-07: resolution failures leave hints
  // untouched; legality failures on resolved ids still taint.)
  let bad_src = @core.NodeId::from_int(99998)
  let bad_tgt = @core.NodeId::from_int(99999)
  let _ = editor.move_node(bad_src, bad_tgt, @core.DropPosition::Before, 0)
  inspect(editor.projection.pending_transforms.val.length(), content="1")
  inspect(
    editor.projection.pending_transforms.val[0]
    is @core.IdentityTransform::Wrap(inner=_),
    content="true",
  )
}

///|
test "multi-span authority batch replays once and matches fresh parse" {
  let editor = try! @probe.new_test_editor("multi-span-target")
  editor.set_text("ab")
  let parser = editor.projection.parser
  let watch : @reactive.LastGood[Unit, Unit] = parser.keep_last_good(_ => {
    Accept(())
  })
  defer watch.detach()
  let before = parser.current_snapshot()
  let phases : Array[ProjectionObservationPhase] = []
  let (_, accepted) = editor.observe_projection_during(
    phase => phases.push(phase),
    () => {
      editor.apply_span_edits(
        [
          { start: 0, delete_len: 0, inserted: "x", },
          { start: 2, delete_len: 0, inserted: "y", },
        ],
        @core.FocusHint::RestoreCursor,
        0,
      )
    },
  )
  assert_true(accepted)
  assert_eq(editor.get_text(), "xaby")
  let after = parser.current_snapshot()
  assert_eq(after.revision, before.revision + 1)
  guard parser.edits_between(from=before, to=after) is Recorded([changes]) else {
    fail("expected one recorded batch")
  }
  assert_eq(changes.iter().collect(), [
    { start: 0, end: 0, text: "x", },
    { start: 2, end: 2, text: "y", },
  ])
  let fresh = try! @probe.new_test_editor("multi-span-fresh")
  fresh.set_text("xaby")
  assert_eq(try! @probe.get_test_ast(editor), try! @probe.get_test_ast(fresh))
  assert_eq(
    (try! editor.parser_syntax_tree()).read_or_abort(),
    (try! fresh.parser_syntax_tree()).read_or_abort(),
  )
  assert_eq(
    (try! editor.parser_diagnostics()).read_or_abort(),
    (try! fresh.parser_diagnostics()).read_or_abort(),
  )
  assert_eq(phases, [
    ProjectionObservationPhase::AuthorityAccepted,
    ProjectionObservationPhase::CommittedTransitionSettled,
    ProjectionObservationPhase::ProjectionMirrorSynchronized,
  ])
  assert_true(editor.undo())
  let undone = parser.current_snapshot()
  assert_eq(undone.source, "ab")
  assert_eq(undone.revision, after.revision + 1)
  guard parser.edits_between(from=after, to=undone) is Recorded([inverse]) else {
    fail("missing undo replay")
  }
  assert_eq(inverse.iter().collect(), [
    { start: 0, end: 1, text: "", },
    { start: 3, end: 4, text: "", },
  ])
  assert_true(editor.redo())
  let redone = parser.current_snapshot()
  assert_eq(redone.source, "xaby")
  assert_eq(redone.revision, undone.revision + 1)
  guard parser.edits_between(from=undone, to=redone) is Recorded([forward]) else {
    fail("missing redo replay")
  }
  assert_eq(forward.iter().collect(), [
    { start: 0, end: 0, text: "x", },
    { start: 2, end: 2, text: "y", },
  ])
}

///|
test "multi-span parser failure preserves accepted final causal version" {
  let editor = @probe.new_test_editor("multi-span-failure")
  editor.set_text("ab")
  // Diverge the parser mirror from the authority text so the batch's
  // committed change set cannot apply to it.
  editor.projection.parser.replace_source("abc")
  let before_version = editor.get_version()
  let result : Result[Unit, Error] = Ok(
    editor.apply_span_edits(
      [
        { start: 0, delete_len: 0, inserted: "x", },
        { start: 2, delete_len: 0, inserted: "y", },
      ],
      @core.FocusHint::RestoreCursor,
      0,
    ),
  ) catch {
    error => Err(error)
  }
  assert_true(result is Err(_))
  assert_eq(editor.get_text(), "xaby")
  assert_true(editor.get_version() != before_version)
  assert_false(editor.is_parser_healthy())
  let projection_rejected = try {
    ignore(editor.get_proj_node())
    false
  } catch {
    Failure::Failure(_) => true
  }
  assert_true(projection_rejected)
  let replay = @probe.new_test_editor("multi-span-replay")
  replay.apply_sync(editor.export_all())
  assert_eq(replay.get_text(), "xaby")
  assert_eq(replay.get_version(), editor.get_version())
}
