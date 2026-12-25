///|
/// What a person would call the document: its first line that is not blank. It
/// is read without parsing Markdown, which very deep nesting can crash.
fn heading(text : String) -> String {
  for line in text.split("\n") {
    let words = line.trim_start(chars="# \t").trim()
    if words != "" {
      return words.to_owned()
    }
  }
  ""
}

///|
/// File systems allow 255 bytes, and one character can take four.
const MAX_NAME_CHARS : Int32 = 50

///|
/// The name of the file for a document with this heading, without number and
/// extension. It never leaves the folder, hides the file or looks like a
/// Recovery.
fn base_name(heading : String) -> String {
  let kept = heading
    .iter()
    .map(char => if char == '/' || char.is_control() { ' ' } else { char })
    .take(MAX_NAME_CHARS)
  let name = String::from_iter(kept).trim_start(chars=". ").trim().to_owned()
  if name == "" {
    "untitled"
  } else if is_recovery("\{name}.md") {
    name.replace_all(old=".", new=" ")
  } else {
    name
  }
}

///|
fn numbered(base : String, number : Int32) -> String {
  if number == 1 {
    "\{base}.md"
  } else {
    "\{base}-\{number}.md"
  }
}

///|
/// Where the local text of `path` goes when the cloud has another one.
fn recovery_path(path : String, number : Int32) -> String {
  numbered("\{path.strip_suffix(".md").unwrap_or(path)}.recovery", number)
}

///|
fn is_recovery(path : String) -> Bool {
  path =~ re"\.recovery(-[0-9]+)?\.md$"
}
