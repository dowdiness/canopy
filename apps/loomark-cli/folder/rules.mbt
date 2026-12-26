///|
/// What to do with one linked document.
priv enum Action {
  Nothing
  /// Both sides have the same text: remember it.
  Agree
  /// Write the cloud text to the file.
  Receive
  /// Send the text of the file.
  Send
  DeleteInCloud
  DeleteFile
  /// Keep the text of the file as a Recovery, then write the cloud text.
  KeepBoth
  /// The document is gone. A file that is left has newer text, and is a new one.
  Unlink
}

///|
/// `None` means that a side has no such document any more. `agreed` is the text
/// both sides last had.
fn decide(file~ : String?, agreed~ : String, cloud~ : String?) -> Action {
  match (file, cloud) {
    (None, None) => Unlink
    (Some(file), None) => if file == agreed { DeleteFile } else { Unlink }
    (None, Some(cloud)) => if cloud == agreed { DeleteInCloud } else { Receive }
    (Some(file), Some(cloud)) =>
      if file == cloud {
        if file == agreed {
          Nothing
        } else {
          Agree
        }
      } else if file == agreed {
        Receive
      } else if cloud == agreed {
        Send
      } else {
        KeepBoth
      }
  }
}

///|
/// Which of the `added` files, given by path and text, are the missing documents
/// under another name: first those whose path differs only in upper and lower
/// case, which some file systems take for the same file, then those with the same
/// text, then those that share at least half of their lines. A pair counts only
/// when neither side has another candidate.
fn[Id : Eq] find_renamed(
  missing : Array[(Id, String, String)],
  added : Array[(String, String)],
) -> Array[(Id, String)] {
  let renamed : Array[(Id, String)] = []
  let tests : Array[((Id, String, String), (String, String)) -> Bool] = [
    (old, new) => old.1.to_lower() == new.0.to_lower(),
    (old, new) => old.2 == new.1,
    (old, new) => alike(old.2, new.1),
  ]
  for same in tests {
    let pairs : Array[(Id, String)] = []
    for old in missing {
      for new in added {
        if !renamed.iter().any(pair => pair.0 == old.0 || pair.1 == new.0) &&
          same(old, new) {
          pairs.push((old.0, new.0))
        }
      }
    }
    for pair in pairs {
      if pairs.iter().filter(other => other.0 == pair.0).count() == 1 &&
        pairs.iter().filter(other => other.1 == pair.1).count() == 1 {
        renamed.push(pair)
      }
    }
  }
  renamed
}

///|
/// Blank lines say nothing about where a text comes from.
fn alike(a : String, b : String) -> Bool {
  let lines = (text : String) => {
    text.split("\n").filter(line => line.trim() != "").to_array()
  }
  let (a, b) = (lines(a), lines(b))
  let unmatched : Map[StringView, Int32] = Map([])
  for line in a {
    unmatched[line] = unmatched.get(line).unwrap_or(0) + 1
  }
  let mut shared = 0
  for line in b {
    if unmatched.get(line) is Some(left) && left > 0 {
      unmatched[line] = left - 1
      shared += 1
    }
  }
  4 * shared >= a.length() + b.length() && shared > 0
}
