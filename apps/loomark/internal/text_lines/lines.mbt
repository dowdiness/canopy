///|
/// An immutable UTF-16 line index. It knows no Markdown or presentation policy.
pub struct TextLines {
  priv text : String
  priv lines : ArrayView[String]
  priv starts : ArrayView[Int32]
}

///|
fn index_lines(text : String, lines : ArrayView[String]) -> TextLines {
  let starts : Array[Int32] = Array(capacity=lines.length())
  let mut offset = 0
  for line in lines {
    starts.push(offset)
    offset += line.length() + 1
  }
  { text, lines, starts: starts[:], }
}

///|
pub fn TextLines::TextLines(text : String) -> TextLines {
  let lines = text.split("\n").map(line => line.to_owned()).to_array()
  index_lines(text, lines[:])
}

///|
pub fn TextLines::text(self : TextLines) -> String {
  self.text
}

///|
pub fn TextLines::lines(self : TextLines) -> ArrayView[String] {
  self.lines
}

///|
/// Index by zero-based line number, not UTF-16 offset.
#alias("_[_]")
pub fn TextLines::at(self : Self, line : Int32) -> String {
  self.lines[line]
}

///|
fn TextLines::line_at(self : TextLines, offset : Int32) -> Int32 {
  match self.starts.binary_search(offset) {
    Ok(index) => index
    Err(index) => index - 1
  }
}

///|
#valtype
#derive(Eq, @debug.Debug)
pub struct TextPosition {
  line : Int32
  column : Int32
}

///|
/// Offsets must belong to this text, including its end. An invalid offset is
/// a caller error, not a request for the closest line.
pub fn TextLines::position(self : TextLines, offset : Int32) -> TextPosition {
  guard 0 <= offset && offset <= self.text.length() else {
    abort("offset outside source text")
  }
  let line = self.line_at(offset)
  { line, column: offset - self.starts[line], }
}

///|
/// The lines touched by a selection in this immutable source. A range's end
/// is exclusive; a caret on a line break belongs to the preceding line.
#valtype
#derive(Eq, @debug.Debug)
pub enum SelectedLines {
  Caret(Int32)
  Span(first~ : Int32, last~ : Int32)
}

///|
#derive(Eq, @debug.Debug)
pub suberror InvalidSelection {
  OutsideText(start~ : Int32, end~ : Int32, length~ : Int32)
}

///|
/// Parse both endpoints together. Resolved lines never repeat offset checks.
pub fn TextLines::selected_lines(
  self : TextLines,
  start~ : Int32,
  end~ : Int32,
) -> SelectedLines raise InvalidSelection {
  guard 0 <= start && start <= end && end <= self.text.length() else {
    raise OutsideText(start~, end~, length=self.text.length())
  }
  if start == end {
    Caret(self.line_at(start))
  } else {
    Span(first=self.line_at(start), last=self.line_at(end - 1))
  }
}
