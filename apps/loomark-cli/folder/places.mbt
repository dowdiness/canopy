///|
/// Where a document with a path goes in this folder.
priv enum Place {
  Free(String)
  /// Something has this name already.
  Taken(String)
  /// A link or a file is where a folder has to be.
  Unreachable
}

///|
/// Find the place of a path. Folders and files that are there keep their
/// spelling, because names that differ only in the case of ASCII letters are the
/// same. Links are not followed, so what is written there stays in the folder.
async fn &Folder::place_of(
  self : &Folder,
  path : @protocol.DocumentPath,
) -> Place {
  let names = path.value().split("/").to_array()
  let mut place = ""
  for i, name in names {
    let there = self.names_in(place)
    let found = if there.contains(name.to_owned()) {
      Some(name.to_owned())
    } else {
      there.iter().find_first(other => name.equal_ignore_ascii_case(other))
    }
    let is_last = i == names.length() - 1
    guard found is Some(found) else {
      return Free(
        "\{place}\{names[i:].iter().map(name => name.to_owned()).join("/")}",
      )
    }
    if is_last {
      return Taken("\{place}\{found}")
    }
    guard self.is_folder("\{place}\{found}") else { return Unreachable }
    place = "\{place}\{found}/"
  }
  Unreachable
}

///|
fn path_of_file(path : String) -> @protocol.DocumentPath? {
  Some(@protocol.DocumentPath::parse(path)) catch {
    _ => None
  }
}

///|
/// What the cloud says about a document.
priv enum Listed {
  Gone
  Live(@protocol.SavedRevision, @protocol.DocumentPath?)
}

///|
fn Pass::path_in_cloud(
  self : Pass,
  id : @protocol.DocumentId,
) -> @protocol.DocumentPath? {
  if self.listed.get(id) is Some(Live(_, path)) {
    path
  } else {
    None
  }
}

///|
/// The document that has a path in the cloud.
fn Pass::owner(
  self : Pass,
  path : @protocol.DocumentPath,
) -> @protocol.DocumentId? {
  self.listed
  .iter()
  .find_first(entry => entry.1 is Live(_, Some(other)) && other == path)
  .map(entry => entry.0)
}

///|
/// The document that has a file here, or had it when it was last seen.
fn Pass::document_at(self : Pass, path : String) -> Document? {
  self.documents
  .values()
  .find_first(document => document.path.equal_ignore_ascii_case(path))
}

///|
/// Give every document the same path on both sides. A document may have to wait
/// until another one has left the place it goes to.
async fn Pass::agree_on_paths(
  self : Pass,
  ids : Array[@protocol.DocumentId],
) -> Unit {
  let mut left = ids
  while !left.is_empty() {
    let waiting = []
    for id in left {
      if !self.agree_on_path(self.documents[id]) {
        waiting.push(id)
      }
    }
    if waiting.length() == left.length() && !self.open_ring(waiting) {
      for id in waiting {
        if self.in_the_way(self.documents[id], waiting) is Some(path) {
          self.ask_about(path, PathTaken)
        }
      }
      return
    }
    left = waiting
  }
}

///|
/// The file that needs another name before this document can go on, unless it
/// belongs to a document that waits itself, or to none. Those are reported on
/// their own.
fn Pass::in_the_way(
  self : Pass,
  document : Document,
  waiting : Array[@protocol.DocumentId],
) -> String? {
  if self.path_action(document) is FollowCloud {
    guard self.path_in_cloud(document.id) is Some(path) &&
      self.document_at(path.value()) is Some(other) &&
      self.contents.state_of(other.path) is Text(_) &&
      (!waiting.contains(other.id) || self.is_in_ring(document, waiting)) else {
      return None
    }
    Some(other.path)
  } else {
    Some(document.path)
  }
}

///|
/// Whether something that is no text to sync has this place. It is reported.
fn Pass::is_blocked(self : Pass, place : String) -> Bool {
  match self.contents.state_of(place) {
    // What is ignored, or does not end in .md, is not looked at.
    _ if self.contents.ignored.covers(place) || !place.has_suffix(".md") =>
      self.ask_about(place, PathTaken)
    Unusable(reason) => self.ask_about(place, reason)
    // It appeared after the folder was read.
    Missing => self.outdated = true
    Text(_) => return false
  }
  true
}

///|
fn Pass::path_action(self : Pass, document : Document) -> PathAction {
  compare_paths(
    here=path_of_file(document.path),
    agreed=document.agreed_path,
    cloud=self.path_in_cloud(document.id),
  )
}

///|
/// False when another document has the place.
async fn Pass::agree_on_path(self : Pass, document : Document) -> Bool {
  let cloud = self.path_in_cloud(document.id)
  match self.path_action(document) {
    AgreeOnPath => {
      if document.agreed_path != cloud {
        self.remember({ ..document, agreed_path: cloud, })
      }
      true
    }
    SendPath => self.send_path(document)
    FollowCloud => self.follow(document, cloud.unwrap())
  }
}

///|
/// Tell the cloud where the file is. The text stays as the cloud has it, so this
/// says nothing about the revision that both sides agreed on.
async fn Pass::send_path(self : Pass, document : Document) -> Bool {
  if !self.can_send {
    if document.agreed_path is Some(_) {
      self.ask_about(document.path, ReadOnlyToken)
    }
    return true
  }
  guard path_of_file(document.path) is Some(path) else {
    self.ask_about(document.path, UnsupportedName)
    return true
  }
  guard self.listed.get(document.id) is Some(Live(revision, earlier)) else {
    fail("the path of a document that is not in the cloud")
  }
  if self.owner(path) is Some(_) {
    return false
  }
  let answer = self.cloud.send(document.id, {
    id: @protocol.OperationId::parse(new_id()),
    change: Move(@protocol.BaseRevision::from_saved(revision), path),
  })
  match answer {
    None => self.outdated = true
    Some(revision) => {
      self.listed[document.id] = Live(revision, Some(path))
      self.remember({ ..document, agreed_path: Some(path), })
      if earlier is Some(earlier) {
        self.report_move(earlier.value(), document.path, "cloud")
      }
    }
  }
  true
}

///|
async fn Pass::follow(
  self : Pass,
  document : Document,
  path : @protocol.DocumentPath,
) -> Bool {
  match self.folder.place_of(path) {
    Unreachable => self.ask_about(path.value(), NotAFile)
    Taken(place) => return self.is_blocked(place)
    Free(place) => {
      if self.document_at(place) is Some(_) {
        return false
      }
      if self.move_file(document, place, agreed_path=Some(path)) {
        let from = self.parked.get(document.id).unwrap_or(document.path)
        self.report_move(from, place, "folder")
      }
    }
  }
  true
}

///|
/// Where the file goes is remembered first. If the run ends before the move is
/// remembered, the file is still known to be this document.
async fn Pass::move_file(
  self : Pass,
  document : Document,
  place : String,
  agreed_path~ : @protocol.DocumentPath?,
) -> Bool {
  self.remember({ ..document, moving_to: Some(place), agreed_path: None, })
  let moved = self.folder.rename(document.path, place)
  if moved {
    if self.contents.texts.get(document.path) is Some(text) {
      self.contents.texts.remove(document.path)
      self.contents.texts[place] = text
    }
    self.remember({ ..document, path: place, moving_to: None, agreed_path, })
  } else {
    self.remember(document)
    self.refused_place(place)
  }
  moved
}

///|
/// What to say when the disk did not take a file at a free place.
async fn Pass::refused_place(self : Pass, place : String) -> Unit {
  if self.folder.holds(place, None) {
    // The file that was to be moved is gone, or this place was free again.
    self.outdated = true
  } else {
    self.ask_about(place, PathTaken)
  }
}

///|
/// When documents wait for each other's places in a ring, move the file of one
/// of them to another name for a moment. Nothing is agreed about that name, so it
/// is never sent.
async fn Pass::open_ring(
  self : Pass,
  waiting : Array[@protocol.DocumentId],
) -> Bool {
  for id in waiting {
    let document = self.documents[id]
    guard self.is_in_ring(document, waiting) else { continue }
    for number in 2..<100 {
      let name = path_of_file(numbered(extensible(document.path), number))
      guard name is Some(name) && self.owner(name) is None else { continue }
      if self.folder.place_of(name) is Free(place) &&
        !self.contents.ignored.covers(place) &&
        self.document_at(place) is None &&
        self.move_file(document, place, agreed_path=None) {
        self.parked[id] = document.path
        return true
      }
    }
  }
  false
}

///|
fn Pass::is_in_ring(
  self : Pass,
  document : Document,
  waiting : Array[@protocol.DocumentId],
) -> Bool {
  let mut at = document
  for _ in waiting {
    guard self.path_action(at) is FollowCloud &&
      self.path_in_cloud(at.id) is Some(path) &&
      self.document_at(path.value()) is Some(next) &&
      waiting.contains(next.id) else {
      return false
    }
    if next.id == document.id {
      return true
    }
    at = next
  }
  false
}

///|
/// Whether a move that was cut short had moved the file.
async fn &Folder::finish_move(self : &Folder, document : Document) -> Document {
  guard document.moving_to is Some(place) else { return document }
  let moved = self.holds(document.path, None) && !self.holds(place, None)
  let path = if moved { place } else { document.path }
  { ..document, path, moving_to: None, }
}
