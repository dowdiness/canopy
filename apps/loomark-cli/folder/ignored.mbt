///|
/// The files that `.loomarkignore` keeps out of syncing. Patterns read as they
/// do in `.gitignore`.
priv struct Ignored(Array[Pattern])

///|
/// `parts` are matched against the names in a path. `**` stands for any number
/// of folders.
priv struct Pattern {
  parts : Array[String]
  only_folders : Bool
}

///|
priv suberror UnsupportedPattern {
  UnsupportedPattern(line~ : Int32, pattern~ : String)
}

///|
fn Ignored::parse(text : String) -> Ignored raise UnsupportedPattern {
  let patterns = []
  let mut line = 0
  for written in text.split("\n") {
    line += 1
    let pattern = written.trim().to_owned()
    if pattern == "" || pattern.has_prefix("#") {
      continue
    }
    guard Pattern::parse(pattern) is Some(parsed) else {
      raise UnsupportedPattern(line~, pattern~)
    }
    patterns.push(parsed)
  }
  Ignored(patterns)
}

///|
fn Pattern::parse(pattern : String) -> Pattern? {
  let only_folders = pattern.has_suffix("/")
  let path = pattern.strip_suffix("/").unwrap_or(pattern)
  let parts = path.split("/").map(part => part.to_owned()).to_array()
  match parts {
    // A slash anywhere but at the end ties the pattern to the synced folder.
    [""] => return None
    ["", ..] => ignore(parts.remove(0))
    [_] => parts.insert(0, "**")
    _ => ()
  }
  for part in parts {
    let unsupported = part is ("" | "." | "..") ||
      (part != "**" && part.contains("**")) ||
      part.iter().any(char => char is ('!' | '?' | '[' | ']' | '\\'))
    guard !unsupported else { return None }
  }
  Some({ parts, only_folders, })
}

///|
/// Whether a pattern names the file at `path`, or a folder around it.
fn Ignored::covers(self : Ignored, path : String) -> Bool {
  let names = path.split("/").to_array()
  self.0
  .iter()
  .any(pattern => {
    (1)
    .until(names.length() + 1)
    .any(depth => {
      (depth < names.length() || !pattern.only_folders) &&
      path_matches(pattern.parts, names[:depth])
    })
  })
}

///|
fn path_matches(
  parts : ArrayView[String],
  names : ArrayView[StringView],
) -> Bool {
  match (parts, names) {
    ([], []) => true
    // What is inside a folder, but not the folder itself.
    (["**"], names) => !names.is_empty()
    (["**", .. later] as parts, names) =>
      path_matches(later, names) ||
      (names is [_, .. rest] && path_matches(parts, rest))
    ([part, .. parts], [name, .. names]) =>
      name_matches(part, name) && path_matches(parts, names)
    _ => false
  }
}

///|
/// `*` stands for any text inside one name.
fn name_matches(part : StringView, name : StringView) -> Bool {
  match part.find("*") {
    None => part == name
    Some(start) => {
      guard name.strip_prefix(part[:start]) is Some(rest) else { return false }
      let mut rest = rest
      let pieces = part[start + 1:].split("*").to_array()
      for i, piece in pieces {
        if i == pieces.length() - 1 {
          return rest.has_suffix(piece)
        }
        guard rest.find(piece) is Some(at) else { return false }
        rest = rest[at + piece.length():]
      }
      true
    }
  }
}
