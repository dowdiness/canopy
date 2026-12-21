///|
/// A multi-change CodeMirror batch reaches the source store as one change set
/// in the coordinates of the document before the batch.
///
/// Base document `abcdef`, one batch with two replaced ranges (CodeMirror
/// yields them ascending and non-overlapping, in pre-batch coordinates):
///   - replace [1,2) "b" with "XY"
///   - delete  [4,5) "e"
/// Worked by hand: "a" + "XY" + "cd" + "" + "f" = "aXYcdf".
test "multi-change batch becomes one change set in pre-batch coordinates" {
  let changes = [
    @codemirror.ChangeDelta::new(1, 2, "XY"),
    @codemirror.ChangeDelta::new(4, 5, ""),
  ]
  let change_set = match codemirror_change_set("abcdef", changes, "aXYcdf") {
    Some(change_set) => change_set
    None => abort("expected the batch to fit the base document")
  }
  let edits = change_set.iter().collect()
  inspect(edits.length(), content="2")
  inspect(edits[0].start, content="1")
  inspect(edits[0].deleted_length(), content="1")
  inspect(edits[0].text, content="XY")
  inspect(edits[1].start, content="4")
  inspect(edits[1].deleted_length(), content="1")
  inspect(edits[1].text, content="")
}

///|
/// Offsets are UTF-16 code units end to end, so a change spanning a non-BMP
/// (surrogate-pair) glyph deletes two code units. Base `a😀b` (code units:
/// a=0, 😀=1..3, b=3); replace the emoji span [1,3) with "z" -> "azb".
test "code-unit coordinates survive a non-BMP change" {
  let change_set = match
    codemirror_change_set(
      "a😀b",
      [@codemirror.ChangeDelta::new(1, 3, "z")],
      "azb",
    ) {
    Some(change_set) => change_set
    None => abort("expected the change to fit the base document")
  }
  let edits = change_set.iter().collect()
  inspect(edits.length(), content="1")
  inspect(edits[0].start, content="1")
  inspect(edits[0].deleted_length(), content="2")
}

///|
/// The batch was made against a different text than the adapter holds: either
/// it does not fit the base document or it does not produce the editor's text.
test "a batch that does not take the base to the editor's text is stale" {
  // Out of bounds for a six-unit base.
  assert_true(
    codemirror_change_set(
      "abcdef",
      [@codemirror.ChangeDelta::new(5, 9, "")],
      "abcde",
    )
    is None,
  )
  // Fits, but the editor reports a different result.
  assert_true(
    codemirror_change_set(
      "abcdef",
      [@codemirror.ChangeDelta::new(0, 1, "z")],
      "zbcdeX",
    )
    is None,
  )
}
