///|
/// Bridge from a CodeMirror change batch to one loom change set.
///
/// CodeMirror reports every replaced range of a delivered batch in the
/// coordinates of the document *before* that batch, which is the coordinate
/// space of a `@text_change.ChangeSet` over that document.

///|
/// The change set that takes `base_doc` to `expected_doc` through `changes`,
/// or `None` when the batch does not fit `base_doc` or does not produce
/// `expected_doc` — the editor was not editing the text the adapter holds.
fn codemirror_change_set(
  base_doc : String,
  changes : Array[@codemirror.ChangeDelta],
  expected_doc : String,
) -> @text_change.ChangeSet? {
  let edits : Array[@text_change.Edit] = changes.map(change => {
    start: change.from,
    end: change.to,
    text: change.insert,
  })
  let change_set = @text_change.ChangeSet(source=base_doc, edits~) catch {
    _ => return None
  }
  let applied = change_set.apply(base_doc) catch { _ => return None }
  guard applied == expected_doc else { return None }
  Some(change_set)
}
