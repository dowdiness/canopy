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
// Native string equality compares chunks without a JS loop over each UTF-16 unit.
fn common_prefix_length(
  before : String,
  after : String,
  limit : Int32,
) -> Int32 {
  for matched = 0, upper_bound = limit; matched < upper_bound; {
    let candidate = matched + (upper_bound - matched + 1) / 2
    if before.unsafe_substring(start=matched, end=candidate) ==
      after.unsafe_substring(start=matched, end=candidate) {
      continue candidate, upper_bound
    }
    continue matched, candidate - 1
  } nobreak {
    matched
  }
}

///|
fn common_suffix_length(
  before : String,
  after : String,
  limit : Int32,
) -> Int32 {
  for matched = 0, upper_bound = limit; matched < upper_bound; {
    let candidate = matched + (upper_bound - matched + 1) / 2
    if before.unsafe_substring(
        start=before.length() - candidate,
        end=before.length() - matched,
      ) ==
      after.unsafe_substring(
        start=after.length() - candidate,
        end=after.length() - matched,
      ) {
      continue candidate, upper_bound
    }
    continue matched, candidate - 1
  } nobreak {
    matched
  }
}

///|
/// Returns the minimal UTF-16 `@text_change.Edit` turning `before` into `after`,
/// or `None` when they are identical.
pub fn diff_edit(before : String, after : String) -> @text_change.Edit? {
  if before == after {
    return None
  }
  let shared_length = if before.length() < after.length() {
    before.length()
  } else {
    after.length()
  }
  let start = common_prefix_length(before, after, shared_length)
  let suffix = common_suffix_length(before, after, shared_length - start)
  Some({
    start,
    end: before.length() - suffix,
    text: after.unsafe_substring(start~, end=after.length() - suffix),
  })
}

///|
/// Returns a new index without changing `self`; unchanged text returns `None`.
pub fn TextLines::replace_text(self : TextLines, text : String) -> LineEdit? {
  guard diff_edit(self.text, text) is Some(edit) else { return None }
  let first = self.line_at(edit.start)
  let last = self.line_at(edit.end)
  // Native selection and edit offsets may split UTF-16 surrogate pairs.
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
