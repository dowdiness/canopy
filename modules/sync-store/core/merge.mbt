///|
/// Lines of a base text and what replaces them. Without lines of the base, it
/// inserts before `start`.
#derive(Eq)
priv struct Hunk {
  start : Int32
  end : Int32
  lines : Array[StringView]
}

///|
fn lines_of(text : String) -> Array[StringView] {
  text.split("\n").collect()
}

///|
/// What makes `after` of `before`. Lines that were only rewritten are hunks of
/// their own, so that a change to one says nothing about its neighbors.
fn hunks(before : Array[StringView], after : Array[StringView]) -> Array[Hunk] {
  let found : Array[Hunk] = []
  let mut start = 0
  let mut end = 0
  let mut from = 0
  let mut to = 0
  let finish = () => {
    if end - start == to - from {
      for i in 0..<(end - start) {
        found.push({
          start: start + i,
          end: start + i + 1,
          lines: [after[from + i]],
        })
      }
    } else {
      found.push({ start, end, lines: after[from:to].to_owned(), })
    }
  }
  for edit in @diff.Diff(old=before, new=after).edits() {
    match edit {
      Equal(old_index~, new_index~, len~) => {
        finish()
        start = old_index + len
        end = start
        from = new_index + len
        to = from
      }
      Delete(old_len~, ..) => end += old_len
      Insert(new_len~, ..) => to += new_len
    }
  }
  finish()
  found
}

///|
/// The same lines, or the same change.
fn Hunk::clashes(self : Hunk, other : Hunk) -> Bool {
  (self.start < other.end && other.start < self.end) || self == other
}

///|
/// The text with what both sides changed about `base`, line by line. Of a line
/// that both changed, `mine` counts. Of two insertions in one place, `theirs`
/// comes first. Without a base, all lines of both are new.
fn merge(base~ : String?, mine~ : String, theirs~ : String) -> String {
  let base = base.map_or([], lines_of)
  let mine = hunks(base, lines_of(mine))
  let theirs = hunks(base, lines_of(theirs)).filter(hunk => {
    !mine.any(own => own.clashes(hunk))
  })
  let both = [..theirs, ..mine]
  both.sort_by_key(hunk => (hunk.start, hunk.end))
  let merged : Array[StringView] = []
  let mut next = 0
  for hunk in both {
    merged.append(base[next:hunk.start])
    merged.append(hunk.lines)
    next = hunk.end
  }
  merged.append(base[next:])
  merged.join("\n")
}

///|
/// Where a place in the text `before` is in the text `after`: in the same line,
/// also if lines above it came or went.
pub fn moved_place(place : Int32, before~ : String, after~ : String) -> Int32 {
  let old = lines_of(before)
  let new = lines_of(after)
  let mut line = 0
  let mut column = place
  while line < old.length() - 1 && column > old[line].length() {
    column -= old[line].length() + 1
    line += 1
  }
  let mut target = line
  for hunk in hunks(old, new) {
    if hunk.end <= line {
      target += hunk.lines.length() - (hunk.end - hunk.start)
    } else if hunk.start <= line {
      // The line itself changed.
      let last = target - (line - hunk.start) + hunk.lines.length() - 1
      target = @cmp.minimum(target, @cmp.maximum(last, 0))
    }
  }
  let text = new[target]
  column = @cmp.minimum(column, text.length())
  if column > 0 &&
    column < text.length() &&
    text.code_unit_at(column).is_trailing_surrogate() {
    column -= 1
  }
  for i in 0..<target {
    column += new[i].length() + 1
  }
  column
}
