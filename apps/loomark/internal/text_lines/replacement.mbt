///|
/// `source` replaces lines `first` through `first + removed - 1` with
/// `inserted`.
pub struct LineEdit {
  source : TextLines
  first : Int32
  removed : Int32
  inserted : ArrayView[String]
}

///|
/// Returns the minimal UTF-16 `@text_change.Edit` turning `before` into `after`,
/// or `None` when they are identical.
///
/// Falls back to a full-range replacement if `after` contains an unpaired UTF-16
/// surrogate (which JS strings from DOM inputs can represent, while `ChangeSet`
/// rejects).
pub fn diff_edit(before : String, after : String) -> @text_change.Edit? {
  let changes = @text_change.ChangeSet::diff(before, after) catch {
    @text_change.InvalidText =>
      return Some({ start: 0, end: before.length(), text: after, })
    err => abort("unexpected ChangeSet::diff error: \{err}")
  }
  changes.iter().next()
}

///|
/// Returns a new index without changing `self`; unchanged text returns `None`.
pub fn TextLines::replace_text(self : TextLines, text : String) -> LineEdit? {
  guard diff_edit(self.text, text) is Some(edit) else { return None }
  let first = self.line_at(edit.start)
  let last = self.line_at(edit.end)
  let prefix = self.lines[first].unsafe_substring(
    start=0,
    end=edit.start - self.starts[first],
  )
  let suffix = self.lines[last].unsafe_substring(
    start=edit.end - self.starts[last],
    end=self.lines[last].length(),
  )
  // Retained line fragments contain no newline. Split only the changed text;
  // even an empty insertion yields one fragment to join with both edges.
  let inserted = edit.text.split("\n").map(line => line.to_owned()).to_array()
  inserted[0] = prefix + inserted[0]
  let final_index = inserted.length() - 1
  inserted[final_index] = inserted[final_index] + suffix
  let removed = last - first + 1
  let line_count = self.lines.length() - removed + inserted.length()
  let lines = Array::makei(line_count, index => {
    if index < first {
      self.lines[index]
    } else if index < first + inserted.length() {
      inserted[index - first]
    } else {
      self.lines[index - inserted.length() + removed]
    }
  })
  let readonly_lines = ReadOnlyArray::from_array(lines)
  Some({
    source: index_lines(text, readonly_lines),
    first,
    removed,
    inserted: readonly_lines[first:first + inserted.length()],
  })
}
