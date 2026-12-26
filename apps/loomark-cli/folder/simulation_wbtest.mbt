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
            path=None,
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
    Some((revision, Some(text))) => Present(revision, text, time, path=None)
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
    if current != operation.change.base_revision().value() {
      None
    } else {
      let revision = @protocol.SavedRevision::parse(current + 1.0)
      let text = match operation.change {
        Create(text, _, ..) | Save(_, text, _) => Some(text)
        Move(_, _) => self.documents[id].1
        Delete(_) => {
          self.deleted.push(self.documents[id].1.unwrap())
          None
        }
      }
      self.documents[id] = (revision, text)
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
  if !(self.fault == LosesRecoveries && is_recovery(path)) {
    self.files[path] = text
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
  match self.chance.below(20) {
    0..<10 => lines[at] = "\{lines[at]} \{self.word()}".trim().to_owned()
    10..<13 => lines[at] = self.word()
    13..<17 => {
      lines.insert(at + 1, "\{self.word()} x")
      lines.insert(at + 1, "")
    }
    _ => if lines.length() > 3 { ignore(lines.remove(at)) }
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
  self.files.keys().filter(path => !is_recovery(path)).collect()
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
) -> Unit {
  let mut changes = 0
  let after_each_change = () => {
    changes += 1
    if cut_off_after == Some(changes) {
      raise CutOff
    }
    if !quiet && self.chance.in_hundred(3) {
      if self.devices.length() > 1 && self.chance.in_hundred(50) {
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
    for _ in 0..<3 {
      if synchronize(device, self.cloud, can_send~, Report()) {
        break
      }
    }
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
}

///|
async fn People::act(self : People) -> Unit {
  let device = self.chance.pick(self.devices).unwrap()
  let others = self.devices.length() > 1
  let file = self.chance.pick(device.notes())
  match self.chance.below(19) {
    0 => device.files[self.name()] = self.new_text()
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
    13 => self.sync(device, cut_off_after=None, can_send=false)
    14 | 15 | 16 =>
      self.sync(device, cut_off_after=Some(1 + self.chance.below(12)))
    _ => self.sync(device, cut_off_after=None)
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
  for _ in 0..<4 {
    for device in people.devices {
      people.sync(device, cut_off_after=None, quiet=true)
    }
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
  for device in people.devices {
    assert_eq(
      sorted(device.notes().map(path => device.files[path])),
      live,
      msg="a folder and the cloud differ",
    )
    for path, text in device.files {
      if is_recovery(path) {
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
