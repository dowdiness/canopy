///|
/// Protected span used by the boundary tests: characters [10, 15).
fn boundary_span() -> TrackedSpan {
  { start: 10, end: 15, }
}

///|
test "span tracking: replacement or deletion intersecting the span edits it" {
  let span = boundary_span()
  // Replaces exactly the span.
  @debug.assert_eq(span.through(test_edit(10, 5, 3)), None)
  // Partial overlap on the left: deletes [8, 12).
  @debug.assert_eq(span.through(test_edit(8, 4, 0)), None)
  // Partial overlap on the right: replaces [13, 18).
  @debug.assert_eq(span.through(test_edit(13, 5, 1)), None)
  // Complete containment of the edit inside the span.
  @debug.assert_eq(span.through(test_edit(11, 2, 2)), None)
  // Deletion that swallows the whole span.
  @debug.assert_eq(span.through(test_edit(5, 20, 0)), None)
}

///|
test "span tracking: insertion inside edits, insertion at either edge does not" {
  let span = boundary_span()
  @debug.assert_eq(span.through(test_edit(12, 0, 1)), None)
  // Insertion at start lands before the span and shifts it.
  @debug.assert_eq(
    span.through(test_edit(10, 0, 2)),
    Some({ start: 12, end: 17, }),
  )
  // Insertion at end lands after the span and leaves it unchanged.
  @debug.assert_eq(
    span.through(test_edit(15, 0, 2)),
    Some({ start: 10, end: 15, }),
  )
}

///|
test "span tracking: edits strictly before shift, edits after leave the span" {
  let span = boundary_span()
  @debug.assert_eq(
    span.through(test_edit(0, 3, 5)),
    Some({ start: 12, end: 17, }),
  )
  // Deletion ending exactly at start does not touch the span.
  @debug.assert_eq(
    span.through(test_edit(5, 5, 0)),
    Some({ start: 5, end: 10, }),
  )
  // Replacement starting exactly at end does not touch the span.
  @debug.assert_eq(
    span.through(test_edit(15, 3, 0)),
    Some({ start: 10, end: 15, }),
  )
}

///|
test "source journal replays ordered edits and fails closed on reset" {
  let journal = SourceJournal::new()
  journal.record(Edited(test_edit(0, 0, 4)))
  let basis = journal.revision
  journal.record(Edited(test_edit(0, 0, 2)))
  journal.record(Edited(test_edit(40, 1, 0)))
  @debug.assert_eq(
    journal.project(boundary_span(), basis),
    Ok({ start: 12, end: 17, }),
  )
  journal.record(Edited(test_edit(13, 1, 1)))
  @debug.assert_eq(journal.project(boundary_span(), basis), Err(RangeEdited))
  let after_edit = journal.revision
  journal.record(Reset)
  @debug.assert_eq(
    journal.project(boundary_span(), after_edit),
    Err(SourceReset),
  )
  // The live revision itself is a valid, empty replay.
  @debug.assert_eq(
    journal.project(boundary_span(), journal.revision),
    Ok(boundary_span()),
  )
  @debug.assert_eq(
    journal.project(boundary_span(), journal.revision + 1),
    Err(UnknownBasis),
  )
}

///|
test "source journal rejects a basis that fell out of its retained window" {
  let journal = SourceJournal::new()
  for _ in 0..<(SOURCE_JOURNAL_CAPACITY + 1) {
    journal.record(Edited(test_edit(100, 0, 1)))
  }
  @debug.assert_eq(journal.project(boundary_span(), 0), Err(UnknownBasis))
  @debug.assert_eq(journal.project(boundary_span(), 1), Ok(boundary_span()))
}

///|
test "source journal: an owner absent from a valid state cannot resurrect" {
  let journal = SourceJournal::new()
  let osc : TrackedSpan = { start: 0, end: 3, }
  // `alias = osc(…)`: the osc characters survive but bind nothing.
  journal.record(Edited(test_edit(0, 0, 8)))
  journal.record(Edited(test_edit(11, 7, 0)))
  journal.observe_settled([("alias", { start: 0, end: 5, })])
  // Reverse both edits: the same characters bind `osc` again.
  journal.record(Edited(test_edit(0, 8, 0)))
  journal.record(Edited(test_edit(3, 0, 7)))
  journal.observe_settled([("osc", osc)])
  @debug.assert_eq(journal.project(osc, 0), Ok(osc))
  @debug.assert_eq(journal.project(osc, 0, owner="osc"), Err(TargetAbsent))
  // Invalid intermediate states carry no evidence; a valid state that still
  // binds the span keeps continuity.
  let later = journal.revision
  journal.record(Edited(test_edit(30, 0, 1)))
  journal.record(Edited(test_edit(30, 1, 0)))
  journal.observe_settled([("osc", osc)])
  @debug.assert_eq(journal.project(osc, later, owner="osc"), Ok(osc))
}

///|
/// Length of the placeholder document the journal tests edit.
const TEST_DOC_LENGTH : Int32 = 100

///|
/// One change set replacing `old_len` code units at `start` with `new_len`
/// units of placeholder text in a `TEST_DOC_LENGTH` document. The journal
/// reads only positions and lengths.
fn test_edit(
  start : Int32,
  old_len : Int32,
  new_len : Int32,
) -> @text_change.ChangeSet {
  @text_change.ChangeSet::replace(
    old_length=TEST_DOC_LENGTH,
    start~,
    end=start + old_len,
    text="x".repeat(new_len),
  ) catch {
    error => abort("invalid test edit: \{error}")
  }
}

///|
test "span tracking: a change set projects the span through all its edits at once" {
  let span = boundary_span()
  // Both edits are in pre-change coordinates: an insertion before the span and
  // a replacement after it. Neither touches [10, 15).
  let changes = @text_change.ChangeSet(source="x".repeat(TEST_DOC_LENGTH), edits=[
    { start: 2, end: 2, text: "abc", },
    { start: 20, end: 25, text: "", },
  ]) catch {
    error => abort("invalid test changes: \{error}")
  }
  @debug.assert_eq(span.through(changes), Some({ start: 13, end: 18, }))
  // A second edit inside the span edits it, wherever the first one lands.
  let touching = @text_change.ChangeSet(source="x".repeat(TEST_DOC_LENGTH), edits=[
    { start: 2, end: 2, text: "abc", },
    { start: 12, end: 13, text: "y", },
  ]) catch {
    error => abort("invalid test changes: \{error}")
  }
  @debug.assert_eq(span.through(touching), None)
}

///|
test "span tracking: a span outside the changed document has no successor" {
  let span : TrackedSpan = { start: 95, end: 105, }
  @debug.assert_eq(span.through(test_edit(0, 0, 1)), None)
}

///|
test "source journal preserves stepwise boundary where compose collapses it" {
  // Counterexample from text_change README §2:
  // insert "x" before "a" (a), then replace "a" with "y" (b).
  let a = @text_change.ChangeSet::insert(old_length=2, at=0, text="x") catch {
    error => abort("invalid change a: \{error}")
  }
  let b = @text_change.ChangeSet::replace(
    old_length=3,
    start=1,
    end=2,
    text="y",
  ) catch {
    error => abort("invalid change b: \{error}")
  }
  let composed = a.compose(b) catch {
    error => abort("compose failed: \{error}")
  }
  // Offset 0 with After bias disagrees between stepwise projection (1) and
  // composed projection (0) because compose merged the adjacent replacement.
  let step_after_a = a.project_offset(0, bias=After) catch {
    error => abort("project a failed: \{error}")
  }
  let step_after_b = b.project_offset(step_after_a, bias=After) catch {
    error => abort("project b failed: \{error}")
  }
  let composed_after = composed.project_offset(0, bias=After) catch {
    error => abort("project composed failed: \{error}")
  }
  @debug.assert_eq(step_after_b, 1)
  @debug.assert_eq(composed_after, 0)

  // SourceJournal keeps transitions ordered and uncomposed:
  // a span on the trailing "z" ([1, 2) in "az") survives both edits at [2, 3),
  // while a span on "a" ([0, 1)) is marked RangeEdited by b.
  let journal = SourceJournal::new()
  journal.record(Edited(a))
  journal.record(Edited(b))
  @debug.assert_eq(
    journal.project({ start: 1, end: 2, }, 0),
    Ok({ start: 2, end: 3, }),
  )
  @debug.assert_eq(journal.project({ start: 0, end: 1, }, 0), Err(RangeEdited))
}

///|
test "source journal handles empty deltas and evicted resets" {
  let journal = SourceJournal::new()
  let span = boundary_span()
  let empty = @text_change.ChangeSet::empty(TEST_DOC_LENGTH) catch {
    error => abort("invalid empty change: \{error}")
  }
  journal.record(Edited(empty))
  @debug.assert_eq(journal.project(span, 0), Ok(span))

  // A Reset inside the retained window returns SourceReset.
  journal.record(Reset)
  @debug.assert_eq(journal.project(span, 0), Err(SourceReset))
  @debug.assert_eq(journal.project(span, 1), Err(SourceReset))

  // Once the Reset falls out of the retained window, older bases fail closed
  // with UnknownBasis rather than replaying or misreporting SourceReset.
  for _ in 0..<(SOURCE_JOURNAL_CAPACITY + 1) {
    journal.record(Edited(empty))
  }
  @debug.assert_eq(journal.project(span, 0), Err(UnknownBasis))
  @debug.assert_eq(journal.project(span, 1), Err(UnknownBasis))
  @debug.assert_eq(journal.project(span, journal.first_retained), Ok(span))
}
