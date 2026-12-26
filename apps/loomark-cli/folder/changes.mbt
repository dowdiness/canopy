///|
/// Lines `start` up to `end` of the earlier text became `lines`.
#derive(Eq)
priv struct Change {
  start : Int32
  end : Int32
  lines : Array[StringView]
}

///|
fn changes_between(earlier : String, later : String) -> Array[Change] {
  let old = earlier.split("\n").to_array()
  let new = later.split("\n").to_array()
  let changes : Array[Change] = []
  for edit in @diff.Diff(old~, new~).edits() {
    let change : Change = match edit {
      Equal(..) => continue
      Delete(old_index~, old_len~, ..) =>
        { start: old_index, end: old_index + old_len, lines: [], }
      Insert(old_index~, new_index~, new_len~) =>
        {
          start: old_index,
          end: old_index,
          lines: new[new_index:new_index + new_len].to_owned(),
        }
    }
    // A replaced line is a deletion and an insertion in the same place.
    if changes.last() is Some(last) && last.end == change.start {
      changes[changes.length() - 1] = {
        start: last.start,
        end: change.end,
        lines: last.lines + change.lines,
      }
    } else {
      changes.push(change)
    }
  }
  changes
}

///|
/// What was changed on the way from `before` to `recovery` and is not yet
/// changed in the same way in `current`, as old and new text for `edit`.
fn missing_changes(
  before~ : String,
  recovery~ : String,
  current~ : String,
) -> Array[(String, String)] {
  let done = changes_between(before, current)
  let lines = before.split("\n").to_array()
  changes_between(before, recovery)
  .filter(change => !done.contains(change))
  .map(change => {
    // `edit` finds a place by its text, so what is new, or blank, comes with
    // the nearest line that says something.
    let mut start = change.start
    let mut end = change.end
    let says_nothing = () => {
      lines[start:end].iter().all(line => line.trim() == "")
    }
    while start > 0 && says_nothing() {
      start -= 1
    }
    while end < lines.length() && says_nothing() {
      end += 1
    }
    let before = lines[start:change.start].to_owned()
    let after = lines[change.end:end].to_owned()
    (
      lines[start:end].to_owned().join("\n"),
      (before + change.lines + after).join("\n"),
    )
  })
}
