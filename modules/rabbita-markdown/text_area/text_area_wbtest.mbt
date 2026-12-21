///|
test "rejected edit invalidates queued full-value input, not later native input" {
  let deleted = InputEdit::{
    owner: "first",
    version: 4,
    change: ReplaceAll("bc"),
  }
  let queued = InputEdit::{
    owner: "first",
    version: 4,
    change: ReplaceAll("bcX"),
  }
  let later_changes = @text_change.ChangeSet::replace(
    old_length=3,
    start=3,
    end=3,
    text="X",
  )
  let later = InputEdit::{
    owner: "first",
    version: 5,
    change: Changes(later_changes),
  }
  assert_eq(admit_edit("first", 4, deleted), Some(ReplaceAll("bc")))
  assert_eq(admit_edit("first", 5, queued), None)
  assert_eq(admit_edit("first", 5, later), Some(Changes(later_changes)))
  assert_eq(admit_edit("second", 4, deleted), None)
}

///|
test "two ordinary edits remain admissible in one input epoch" {
  let first_changes = @text_change.ChangeSet::replace(
    old_length=3,
    start=0,
    end=1,
    text="",
  )
  let second_changes = @text_change.ChangeSet::replace(
    old_length=2,
    start=2,
    end=2,
    text="X",
  )
  let first = InputEdit::{
    owner: "same",
    version: 2,
    change: Changes(first_changes),
  }
  let second = InputEdit::{
    owner: "same",
    version: 2,
    change: Changes(second_changes),
  }
  assert_eq(admit_edit("same", 2, first), Some(Changes(first_changes)))
  assert_eq(admit_edit("same", 2, second), Some(Changes(second_changes)))
  assert_eq(admit_edit("same", 3, first), None)
}

///|
test "TextEdit::apply validates ChangeSet length and stays distinct from ReplaceAll" {
  let full_splice = Changes(
    @text_change.ChangeSet::replace(old_length=3, start=0, end=3, text="xyz"),
  )
  let reset = ReplaceAll("xyz")
  assert_eq(full_splice.apply("abc"), Ok("xyz"))
  assert_eq(reset.apply("abc"), Ok("xyz"))
  assert_true(full_splice != reset)
  assert_eq(
    full_splice.apply("ab"),
    Err(@text_change.LengthMismatch(expected=3, actual=2)),
  )
}

///|
test "decide_input emits ChangeSet or falls back to ReadValue on invalid UTF-16 or length" {
  let before : InputFacts = {
    input_type: "insertText",
    data: Some("X"),
    selection_start: 1,
    selection_end: 1,
    text_length: 3,
  }
  let after : InputFacts = {
    input_type: "insertText",
    data: Some("X"),
    selection_start: 2,
    selection_end: 2,
    text_length: 4,
  }
  let expected = @text_change.ChangeSet::replace(
    old_length=3,
    start=1,
    end=1,
    text="X",
  )
  let (next_state, decision) = decide_input(
    WaitingForInput(before),
    after,
    false,
  )
  assert_true(next_state is Idle)
  guard decision is Emit(Changes(actual)) else { fail("expected Changes") }
  assert_eq(actual, expected)

  let lone_surrogate = b"\x00\xD8".to_unchecked_string()
  let bad_before : InputFacts = { ..before, data: Some(lone_surrogate), }
  let bad_after : InputFacts = { ..after, data: Some(lone_surrogate), }
  let (_, bad_decision) = decide_input(
    WaitingForInput(bad_before),
    bad_after,
    false,
  )
  assert_true(bad_decision is ReadValue)

  let mismatched_after : InputFacts = { ..after, text_length: 99, }
  let (_, mismatched_decision) = decide_input(
    WaitingForInput(before),
    mismatched_after,
    false,
  )
  assert_true(mismatched_decision is ReadValue)
}

///|
test "decide_composition_end emits ChangeSet or falls back to ReadValue on mismatch" {
  let start : CompositionFacts = {
    selection_start: 1,
    selection_end: 2,
    text_length: 4,
  }
  let ended : CompositionFacts = {
    selection_start: 3,
    selection_end: 3,
    text_length: 5,
  }
  let expected = @text_change.ChangeSet::replace(
    old_length=4,
    start=1,
    end=2,
    text="ab",
  )
  guard decide_composition_end(Composing(start), ended, "ab")
    is Emit(Changes(actual)) else {
    fail("expected composition Changes")
  }
  assert_eq(actual, expected)

  let bad_ended : CompositionFacts = { ..ended, text_length: 99, }
  assert_true(
    decide_composition_end(Composing(start), bad_ended, "ab") is ReadValue,
  )
}
