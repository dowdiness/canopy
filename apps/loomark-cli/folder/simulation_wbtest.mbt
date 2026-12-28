// People, a browser and several devices act in a random order, and every run may
// be cut off after any single change. The code under test is the real one: only
// the disk and the network are made up.

///|
priv struct Chance(Ref[UInt64])

///|
fn Chance::below(self : Chance, limit : Int32) -> Int32 {
  let mut x = self.0.val
  x = x ^ (x << 13)
  x = x ^ (x >> 7)
  x = x ^ (x << 17)
  self.0.val = x
  (x % limit.to_uint64()).to_int()
}

///|
fn Chance::in_hundred(self : Chance, percent : Int32) -> Bool {
  self.below(100) < percent
}

///|
fn[X] Chance::pick(self : Chance, items : Array[X]) -> X? {
  if items.is_empty() {
    None
  } else {
    Some(items[self.below(items.length())])
  }
}

///|
priv suberror CutOff

///|
/// Which promise the made-up disk breaks, to show that the checks notice.
#derive(Eq)
priv enum Fault {
  NoFault
  LosesRecoveries
  LosesCopies
  OverlooksEdits
}

///|
priv struct FakeCloud {
  documents : Map[@protocol.DocumentId, (@protocol.SavedRevision, String?)]
  /// Of the documents that have one.
  paths : Map[@protocol.DocumentId, @protocol.DocumentPath]
  answers : Map[@protocol.OperationId, @protocol.SavedRevision]
  deleted : Array[String]
  mut after_each_change : () -> Unit raise
}

///|
fn revision(number : Int32) -> @protocol.SavedRevision raise {
  @protocol.SavedRevision::parse(number.to_double())
}

///|
fn after(revision : @protocol.SavedRevision) -> @protocol.SavedRevision raise {
  @protocol.SavedRevision::parse(revision.value() + 1.0)
}

///|
fn FakeCloud::live(self : FakeCloud) -> Array[@protocol.DocumentId] {
  self.documents
  .iter()
  .filter_map(entry => if entry.1.1 is Some(_) { Some(entry.0) } else { None })
  .collect()
}

///|
fn FakeCloud::is_taken(
  self : FakeCloud,
  path : @protocol.DocumentPath,
  by_other_than~ : @protocol.DocumentId,
) -> Bool {
  self.paths.iter().any(entry => entry.0 != by_other_than && entry.1 == path)
}

///|
impl Cloud for FakeCloud with fn list(self) {
  let time = @protocol.ChangeTime::parse(0.0)
  let entries = self.documents
    .iter()
    .map(entry => {
      let (id, (revision, text)) = entry
      match text {
        Some(text) =>
          @protocol.RemoteEntry::Present(
            id,
            revision,
            heading(text),
            time,
            path=self.paths.get(id),
          )
        None => Deleted(id, revision)
      }
    })
    .collect()
  entries.sort_by_key(entry => entry.document_id())
  (self.after_each_change)()
  entries
}

///|
impl Cloud for FakeCloud with fn open(self, id) {
  let time = @protocol.ChangeTime::parse(0.0)
  let answer : @protocol.RemoteDocument = match self.documents.get(id) {
    None => Missing
    Some((revision, Some(text))) =>
      Present(revision, text, time, path=self.paths.get(id))
    Some((revision, None)) => Deleted(revision)
  }
  (self.after_each_change)()
  answer
}

///|
impl Cloud for FakeCloud with fn send(self, id, operation) {
  let answer = if self.answers.get(operation.id) is Some(revision) {
    Some(revision)
  } else {
    let current = match self.documents.get(id) {
      Some((_, None)) => -1.0
      Some((revision, Some(_))) => revision.value()
      None => 0.0
    }
    let path = match operation.change {
      Create(_, _, path~) => path
      Move(_, path) => Some(path)
      Save(_, _, _) | Delete(_) => None
    }
    if current != operation.change.base_revision().value() ||
      (path is Some(path) && self.is_taken(path, by_other_than=id)) {
      None
    } else {
      let revision = @protocol.SavedRevision::parse(current + 1.0)
      let text = match operation.change {
        Create(text, _, ..) | Save(_, text, _) => Some(text)
        Move(_, _) => self.documents[id].1
        Delete(_) => {
          self.deleted.push(self.documents[id].1.unwrap())
          self.paths.remove(id)
          None
        }
      }
      self.documents[id] = (revision, text)
      if path is Some(path) {
        self.paths[id] = path
      }
      self.answers[operation.id] = revision
      Some(revision)
    }
  }
  (self.after_each_change)()
  answer
}

///|
priv struct FakeFolder {
  files : Map[String, String]
  records : Map[@protocol.DocumentId, Document]
  copies : Array[(String, String)]
  fault : Fault
  /// Whether names that differ only in upper and lower case are the same.
  ignores_case : Bool
  mut after_each_change : () -> Unit raise
}

///|
/// The file that the disk finds under this name.
fn FakeFolder::found(self : FakeFolder, path : String) -> String? {
  self.files
  .keys()
  .find_first(name => {
    name == path || (self.ignores_case && name.to_lower() == path.to_lower())
  })
}

///|
/// Folders keep the spelling they were made with.
fn FakeFolder::spelled(self : FakeFolder, path : String) -> String {
  guard self.ignores_case && path.rev_find("/") is Some(at) else { return path }
  let folder = path[:at + 1]
  for name in self.files.keys() {
    if name.length() > at && name[:at + 1].to_lower() == folder.to_lower() {
      return "\{name[:at + 1]}\{path[at + 1:]}"
    }
  }
  path
}

///|
impl Folder for FakeFolder with fn names_in(self, inside) {
  let names = @set.Set([])
  for path in self.files.keys() {
    if path.strip_prefix(inside) is Some(rest) {
      names.insert(rest.split("/").next().unwrap().to_owned())
    }
  }
  names.iter().collect()
}

///|
impl Folder for FakeFolder with fn is_folder(self, path) {
  self.files.keys().any(name => name.has_prefix("\{path}/"))
}

///|
impl Folder for FakeFolder with fn rename(self, from, to) {
  if self.found(to) is Some(_) || !self.files.contains(from) {
    return false
  }
  let text = self.files[from]
  self.files.remove(from)
  self.files[self.spelled(to)] = text
  (self.after_each_change)()
  true
}

///|
impl Folder for FakeFolder with fn contents(self) {
  let files = self.files.iter().collect()
  files.sort()
  {
    ignored: Ignored::parse(""),
    texts: Map::from_array(files),
    unusable: Map([]),
  }
}

///|
impl Folder for FakeFolder with fn holds(self, path, text) {
  self.fault == OverlooksEdits ||
  self.found(path).map(name => self.files[name]) == text
}

///|
impl Folder for FakeFolder with fn create(self, path, text) {
  if self.found(path) is Some(_) {
    return false
  }
  if !(self.fault == LosesRecoveries && @protocol.is_recovery(path)) {
    self.files[self.spelled(path)] = text
  }
  (self.after_each_change)()
  true
}

///|
impl Folder for FakeFolder with fn replace(self, path, text) {
  self.files[path] = text
  (self.after_each_change)()
}

///|
impl Folder for FakeFolder with fn remove(self, path) {
  self.files.remove(path)
  (self.after_each_change)()
}

///|
impl Folder for FakeFolder with fn keep_copy(self, path, text) {
  if self.fault != LosesCopies {
    self.copies.push((path, text))
  }
  (self.after_each_change)()
  "trash"
}

///|
impl Folder for FakeFolder with fn documents(self) {
  self.records.values().collect()
}

///|
impl Folder for FakeFolder with fn remember(self, document) {
  // What a device remembers must survive being written and read.
  self.records[document.id] = @json.from_json(@json.to_json(document))
  (self.after_each_change)()
}

///|
impl Folder for FakeFolder with fn forget(self, id) {
  self.records.remove(id)
  (self.after_each_change)()
}

///|
/// Everything people do. Each word they write is unique, so that it can be
/// followed.
priv struct People {
  chance : Chance
  cloud : FakeCloud
  devices : Array[FakeFolder]
  /// Nobody deletes or renames a file, or deletes a document. So no document may
  /// go away.
  careful : Bool
  mut words : Int32
  written : @set.Set[String]
  deleted : @set.Set[String]
  mut names : Int32
}

///|
fn unique_words(text : String) -> Iter[String] {
  text
  .split("\n")
  .flat_map(line => line.split(" "))
  .filter(word => word.has_prefix("w"))
  .map(word => word.to_owned())
}

///|
fn insert_all(words : @set.Set[String], more : Iter[String]) -> Unit {
  for word in more {
    words.insert(word)
  }
}

///|
fn People::word(self : People) -> String {
  self.words += 1
  let word = "w\{self.words}"
  self.written.insert(word)
  word
}

///|
fn People::name(self : People) -> String {
  self.names += 1
  "file\{self.names}.md"
}

///|
/// Now and then a name that others use, too.
fn People::place(self : People) -> String {
  if self.chance.in_hundred(40) {
    return self.name()
  }
  let places = [
    "a.md", "b.md", "c.md", "A.md", "notes/a.md", "notes/b.md", "Notes/b.md", "notes/deep/a.md",
  ]
  self.chance.pick(places).unwrap()
}

///|
/// Somebody else moves a document.
fn People::move_in_cloud(self : People) -> Unit raise {
  let path = @protocol.DocumentPath::parse(self.place())
  if self.chance.pick(self.cloud.live()) is Some(id) &&
    !self.cloud.is_taken(path, by_other_than=id) {
    let (revision, text) = self.cloud.documents[id]
    self.cloud.documents[id] = (after(revision), text)
    self.cloud.paths[id] = path
  }
}

///|
/// Two documents change places.
fn People::swap_in_cloud(self : People) -> Unit raise {
  let placed = self.cloud.paths.keys().collect()
  guard self.chance.pick(placed) is Some(a) &&
    self.chance.pick(placed) is Some(b) &&
    a != b else {
    return
  }
  let path = self.cloud.paths[a]
  self.cloud.paths[a] = self.cloud.paths[b]
  self.cloud.paths[b] = path
  for id in [a, b] {
    let (revision, text) = self.cloud.documents[id]
    self.cloud.documents[id] = (after(revision), text)
  }
}

///|
fn People::add_file(self : People, device : FakeFolder) -> Unit {
  let place = self.place()
  if device.found(place) is None {
    device.files[device.spelled(place)] = self.new_text()
  }
}

///|
/// What git does: the files of one folder appear in another one.
fn People::copy_files(self : People, to : FakeFolder) -> Unit {
  let from = self.chance.pick(self.devices).unwrap()
  for path in from.notes() {
    if to.found(path) is None && self.chance.in_hundred(60) {
      to.files[to.spelled(path)] = from.files[path]
    }
  }
}

///|
fn People::new_text(self : People) -> String {
  // Two people may start from the same template.
  if self.chance.in_hundred(40) {
    return "# Daily\n\nnotes"
  }
  let lines = ["# \{self.word()}"]
  for _ in 0..<(2 + self.chance.below(4)) {
    lines.push("")
    lines.push("\{self.word()} x")
  }
  lines.join("\n")
}

///|
fn People::edited(self : People, text : String) -> String {
  let lines = text.split("\n").map(line => line.to_owned()).to_array()
  let at = self.chance.below(lines.length())
  match self.chance.below(22) {
    0..<10 => lines[at] = "\{lines[at]} \{self.word()}".trim().to_owned()
    10..<13 => lines[at] = self.word()
    13..<17 => {
      lines.insert(at + 1, "\{self.word()} x")
      lines.insert(at + 1, "")
    }
    17..<20 => if lines.length() > 3 { ignore(lines.remove(at)) }
    _ => {
      lines.clear()
      lines.push("# \{self.word()}")
    }
  }
  let edited = lines.join("\n")
  let left = @set.Set::from_iter(unique_words(edited))
  for word in unique_words(text) {
    if !left.contains(word) {
      self.deleted.insert(word)
    }
  }
  edited
}

///|
fn People::edit_in_browser(self : People) -> Unit raise {
  if self.chance.pick(self.cloud.live()) is Some(id) {
    let (revision, text) = self.cloud.documents[id]
    self.cloud.documents[id] = (
      after(revision),
      Some(self.edited(text.unwrap())),
    )
  }
}

///|
fn FakeFolder::notes(self : FakeFolder) -> Array[String] {
  self.files.keys().filter(path => !@protocol.is_recovery(path)).collect()
}

///|
fn People::edit_file(self : People, device : FakeFolder) -> Unit {
  if self.chance.pick(device.notes()) is Some(path) {
    device.files[path] = self.edited(device.files[path])
  }
}

///|
/// Run `sync` as a person would: again when asked to.
async fn People::sync(
  self : People,
  device : FakeFolder,
  cut_off_after~ : Int32?,
  quiet~ : Bool = false,
  can_send~ : Bool = true,
) -> Report {
  let mut report = Report()
  let mut changes = 0
  let after_each_change = () => {
    changes += 1
    if cut_off_after == Some(changes) {
      raise CutOff
    }
    if !quiet && self.chance.in_hundred(6) {
      if self.chance.in_hundred(30) {
        self.add_file(device)
      } else if self.devices.length() > 1 && self.chance.in_hundred(30) {
        if self.chance.in_hundred(50) {
          self.move_in_cloud()
        } else {
          self.swap_in_cloud()
        }
      } else if self.devices.length() > 1 && self.chance.in_hundred(50) {
        self.edit_in_browser()
      } else {
        self.edit_file(device)
      }
    }
  }
  device.after_each_change = after_each_change
  self.cloud.after_each_change = after_each_change
  self.cloud.deleted.clear()
  let answers = self.cloud.answers.length()
  try {
    let mut done = false
    for _ in 0..<3 {
      report = Report()
      done = synchronize(device, self.cloud, can_send~, report)
      if done {
        break
      }
    }
    assert_true(done || !quiet, msg="a run never ends")
  } catch {
    CutOff => ()
    error => raise error
  }
  if !can_send {
    assert_eq(self.cloud.answers.length(), answers)
  }
  for text in self.cloud.deleted {
    assert_true(
      device.copies.iter().any(copy => copy.1 == text),
      msg="a cloud text is gone without a copy",
    )
  }
  if self.careful {
    assert_eq(self.cloud.deleted, [], msg="a document went away by itself")
  }
  for path in self.cloud.paths.values() {
    assert_false(
      path.value() =~ re"(?i:(^|/)([abc]|file[0-9]+)-[0-9]+\.md)$",
      msg="a name for a moment reached the cloud",
    )
  }
  let places = device.records.values().map(document => document.path).collect()
  assert_eq(
    places.length(),
    @set.Set::from_iter(places.iter()).length(),
    msg="two documents have one file",
  )
  report
}

///|
/// Give the files that another document leaves no room for a name of their own.
fn People::make_room(
  self : People,
  device : FakeFolder,
  report : Report,
) -> Unit raise {
  // A file that appeared during the run can be there in two spellings.
  let renamed = @set.Set([])
  for asked in report.attention {
    if asked is { "code": "path_taken", "path": String(path), .. } &&
      renamed.insert_and_check(path.to_lower()) {
      guard device.found(path) is Some(name) else { fail("\{path} is no file") }
      let text = device.files[name]
      device.files.remove(name)
      device.files[self.name()] = text
    }
  }
}

///|
async fn People::act(self : People) -> Unit {
  let device = self.chance.pick(self.devices).unwrap()
  let others = self.devices.length() > 1
  let file = self.chance.pick(device.notes())
  match self.chance.below(24) {
    7 | 8 | 9 | 10 | 11 | 12 | 22 if self.careful => self.edit_file(device)
    0 => self.add_file(device)
    23 if others => self.swap_in_cloud()
    19 | 20 if others => self.move_in_cloud()
    21 if others => self.copy_files(device)
    22 =>
      if file is Some(path) {
        let place = self.place()
        if device.found(place) is None {
          let text = device.files[path]
          device.files.remove(path)
          device.files[device.spelled(place)] = text
        }
      }
    1 | 2 | 3 => self.edit_file(device)
    4 | 5 if others => self.edit_in_browser()
    6 if others =>
      self.cloud.documents[@protocol.DocumentId::parse(new_id())] = (
        revision(1),
        Some(self.new_text()),
      )
    7 if others =>
      if self.chance.pick(self.cloud.live()) is Some(id) {
        let (revision, text) = self.cloud.documents[id]
        insert_all(self.deleted, unique_words(text.unwrap()))
        self.cloud.documents[id] = (after(revision), None)
        self.cloud.paths.remove(id)
      }
    8 | 9 as kind =>
      if file is Some(path) {
        let text = device.files[path]
        device.files.remove(path)
        let upper = path.to_upper()
        let name = if path != upper && self.chance.in_hundred(30) {
          upper.replace(old=".MD", new=".md")
        } else {
          self.name()
        }
        device.files[name] = if kind == 8 { text } else { self.edited(text) }
      }
    10 =>
      if file is Some(path) {
        insert_all(self.deleted, unique_words(device.files[path]))
        device.files.remove(path)
      }
    11 =>
      // Take a deleted text back.
      if device.copies.last() is Some((path, text)) &&
        !device.files.contains(path) {
        device.files[path] = text
      }
    12 if others => device.records.clear()
    13 => ignore(self.sync(device, cut_off_after=None, can_send=false))
    14 | 15 | 16 =>
      ignore(self.sync(device, cut_off_after=Some(1 + self.chance.below(12))))
    _ => self.make_room(device, self.sync(device, cut_off_after=None))
  }
}

///|
/// Nothing a person wrote is lost or doubled, and all sides end up the same.
async fn simulate(
  seed : Int32,
  devices : Int32,
  fault~ : Fault = NoFault,
) -> Unit {
  let still : () -> Unit raise = () => ()
  let people = People::{
    chance: Chance({ val: seed.to_uint64() * 2654435761 + 1, }),
    cloud: {
      documents: Map([]),
      paths: Map([]),
      answers: Map([]),
      deleted: [],
      after_each_change: still,
    },
    devices: Array::makei(devices, _ => {
      files: Map([]),
      records: Map([]),
      copies: [],
      fault,
      ignores_case: seed % 2 == 0,
      after_each_change: still,
    }),
    careful: seed % 3 == 0,
    words: 0,
    written: @set.Set([]),
    deleted: @set.Set([]),
    names: 0,
  }
  for _ in 0..<16 {
    people.act()
  }
  let wanted = sorted(
    people.devices[0].notes().map(path => people.devices[0].files[path]),
  )
  for _ in 0..<8 {
    for device in people.devices {
      people.make_room(
        device,
        people.sync(device, cut_off_after=None, quiet=true),
      )
    }
  }
  for device in people.devices {
    let report = people.sync(device, cut_off_after=None, quiet=true)
    let left = report.found()
    left.remove("attention")
    assert_eq(Json::object(left), {}, msg="there is always more to do")
    assert_false(
      report.attention.any(asked => !(asked is { "code": "conflict", .. })),
      msg="a person has to do something again and again",
    )
  }
  let live = sorted(
    people.cloud.live().map(id => people.cloud.documents[id].1.unwrap()),
  )
  let kept = @set.Set([])
  for text in live {
    insert_all(kept, unique_words(text))
    let words = unique_words(text).collect()
    assert_eq(
      words.length(),
      @set.Set::from_iter(words.iter()).length(),
      msg="doubled in \{text}",
    )
  }
  let at_paths = sorted(
    people.cloud
    .live()
    .map(id => {
      let path = people.cloud.paths[id].value().to_lower()
      "\{path}: \{people.cloud.documents[id].1.unwrap()}"
    }),
  )
  for device in people.devices {
    assert_eq(
      sorted(
        device.notes().map(path => "\{path.to_lower()}: \{device.files[path]}"),
      ),
      at_paths,
      msg="a folder and the cloud differ",
    )
    for path, text in device.files {
      if @protocol.is_recovery(path) {
        insert_all(kept, unique_words(text))
      }
    }
    for copy in device.copies {
      insert_all(kept, unique_words(copy.1))
    }
  }
  if devices == 1 {
    assert_eq(live, wanted, msg="the cloud is not what the person left")
  }
  for word in people.written {
    assert_true(
      kept.contains(word) || people.deleted.contains(word),
      msg="\{word} is lost",
    )
  }
}

///|
fn sorted(texts : Array[String]) -> Array[String] {
  texts.sort()
  texts
}

///|
/// How many of these histories went wrong, and the first of them.
async fn failures(
  seeds : Iter[Int32],
  devices : Int32,
  fault~ : Fault = NoFault,
) -> (Int32, String) {
  let mut count = 0
  let mut first = ""
  for seed in seeds {
    simulate(seed, devices, fault~) catch {
      error => {
        if count == 0 {
          first = "seed \{seed}, \{devices} devices: \{@debug.to_string(error)}"
        }
        count += 1
      }
    }
  }
  (count, first)
}

///|
async test "whatever people do, no text is lost" {
  for devices in 1..<=3 {
    assert_eq(failures((1).until(400), devices), (0, ""))
  }
}

///|
async test "the simulation notices a disk that breaks a promise" {
  for fault in [LosesRecoveries, LosesCopies, OverlooksEdits] {
    let (count, _) = failures((1).until(400), 2, fault~)
    assert_true(count > 0)
  }
}
