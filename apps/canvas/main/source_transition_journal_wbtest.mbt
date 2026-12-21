///|
/// Protected span used by the boundary tests: characters [10, 15).
fn boundary_span() -> TrackedSpan {
  { start: 10, end: 15, }
}

///|
test "span tracking: replacement or deletion intersecting the span edits it" {
  let span = boundary_span()
  // Replaces exactly the span.
  @debug.assert_eq(span.through(@core.Edit::new(10, 5, 3)), None)
  // Partial overlap on the left: deletes [8, 12).
  @debug.assert_eq(span.through(@core.Edit::new(8, 4, 0)), None)
  // Partial overlap on the right: replaces [13, 18).
  @debug.assert_eq(span.through(@core.Edit::new(13, 5, 1)), None)
  // Complete containment of the edit inside the span.
  @debug.assert_eq(span.through(@core.Edit::new(11, 2, 2)), None)
  // Deletion that swallows the whole span.
  @debug.assert_eq(span.through(@core.Edit::new(5, 20, 0)), None)
}

///|
test "span tracking: insertion inside edits, insertion at either edge does not" {
  let span = boundary_span()
  @debug.assert_eq(span.through(@core.Edit::new(12, 0, 1)), None)
  // Insertion at start lands before the span and shifts it.
  @debug.assert_eq(
    span.through(@core.Edit::new(10, 0, 2)),
    Some({ start: 12, end: 17, }),
  )
  // Insertion at end lands after the span and leaves it unchanged.
  @debug.assert_eq(
    span.through(@core.Edit::new(15, 0, 2)),
    Some({ start: 10, end: 15, }),
  )
}

///|
test "span tracking: edits strictly before shift, edits after leave the span" {
  let span = boundary_span()
  @debug.assert_eq(
    span.through(@core.Edit::new(0, 3, 5)),
    Some({ start: 12, end: 17, }),
  )
  // Deletion ending exactly at start does not touch the span.
  @debug.assert_eq(
    span.through(@core.Edit::new(5, 5, 0)),
    Some({ start: 5, end: 10, }),
  )
  // Replacement starting exactly at end does not touch the span.
  @debug.assert_eq(
    span.through(@core.Edit::new(15, 3, 0)),
    Some({ start: 10, end: 15, }),
  )
}

///|
test "source journal replays ordered edits and fails closed on reset" {
  let journal = SourceJournal::new()
  journal.record(Edited(@core.Edit::new(0, 0, 4)))
  let basis = journal.revision
  journal.record(Edited(@core.Edit::new(0, 0, 2)))
  journal.record(Edited(@core.Edit::new(40, 1, 0)))
  @debug.assert_eq(
    journal.project(boundary_span(), basis),
    Ok({ start: 12, end: 17, }),
  )
  journal.record(Edited(@core.Edit::new(13, 1, 1)))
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
    journal.record(Edited(@core.Edit::new(100, 0, 1)))
  }
  @debug.assert_eq(journal.project(boundary_span(), 0), Err(UnknownBasis))
  @debug.assert_eq(journal.project(boundary_span(), 1), Ok(boundary_span()))
}

///|
test "source journal: an owner absent from a valid state cannot resurrect" {
  let journal = SourceJournal::new()
  let osc : TrackedSpan = { start: 0, end: 3, }
  // `alias = osc(…)`: the osc characters survive but bind nothing.
  journal.record(Edited(@core.Edit::new(0, 0, 8)))
  journal.record(Edited(@core.Edit::new(11, 7, 0)))
  journal.observe_settled([("alias", { start: 0, end: 5, })])
  // Reverse both edits: the same characters bind `osc` again.
  journal.record(Edited(@core.Edit::new(0, 8, 0)))
  journal.record(Edited(@core.Edit::new(3, 0, 7)))
  journal.observe_settled([("osc", osc)])
  @debug.assert_eq(journal.project(osc, 0), Ok(osc))
  @debug.assert_eq(journal.project(osc, 0, owner="osc"), Err(TargetAbsent))
  // Invalid intermediate states carry no evidence; a valid state that still
  // binds the span keeps continuity.
  let later = journal.revision
  journal.record(Edited(@core.Edit::new(30, 0, 1)))
  journal.record(Edited(@core.Edit::new(30, 1, 0)))
  journal.observe_settled([("osc", osc)])
  @debug.assert_eq(journal.project(osc, later, owner="osc"), Ok(osc))
}
