///|
/// Text's faces, requested together before the index measures its cards.
pub const WRITING_FACE : String = "1em \"iA Writer Quattro\", \"IBM Plex Sans JP\""

///|
/// Cover both the Latin and Japanese unicode ranges when loading Text.
pub const WRITING_SAMPLE : String = "Aあ"

///|
/// Font shorthands whose files Preview's text needs: paragraphs use the
/// regular face and headings the bold one.
pub fn reading_faces() -> Array[String] {
  ["1em \"BIZ UDMincho\"", "bold 1em \"BIZ UDMincho\""]
}

///|
/// Each character of `text` once, in order of first appearance. Loading fonts
/// scans the text it is given, so a long document passes its alphabet instead.
pub fn distinct_characters(text : String) -> String {
  let seen : Set[Char] = Set([])
  let characters = StringBuilder()
  for c in text {
    if !seen.contains(c) {
      seen.insert(c)
      characters.write_char(c)
    }
  }
  characters.to_string()
}
