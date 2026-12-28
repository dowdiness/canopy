// Moments that chance rarely finds: something happens, or the run ends, after
// one certain change.

///|
priv struct Scene {
  cloud : FakeCloud
  device : FakeFolder
  /// In the order of the files that the scene began with.
  ids : Array[@protocol.DocumentId]
}

///|
/// A device and the cloud that agree on these files.
async fn Scene::with_files(files : Array[(String, String)]) -> Scene {
  let scene = Scene::{
    cloud: {
      documents: Map([]),
      paths: Map([]),
      answers: Map([]),
      deleted: [],
      after_each_change: () => (),
    },
    device: {
      files: Map::from_array(files),
      records: Map([]),
      copies: [],
      fault: NoFault,
      ignores_case: false,
      after_each_change: () => (),
    },
    ids: [],
  }
  assert_eq(scene.sync(), "")
  for file in files {
    scene.ids.push(
      scene.device.records
      .values()
      .find_first(document => document.path == file.0)
      .unwrap().id,
    )
  }
  scene
}

///|
/// Sync, and list the code and path of what needs attention.
async fn Scene::sync(self : Scene, can_send~ : Bool = true) -> String {
  let report = Report()
  assert_true(synchronize(self.device, self.cloud, can_send~, report))
  report.attention
  .map(asked => {
    match asked {
      { "code": String(code), "path": String(path), .. } => "\{code} \{path}"
      { "code": String(code), .. } => code
      _ => "?"
    }
  })
  .join(", ")
}

///|
async fn Scene::sync_until(
  self : Scene,
  is_time : () -> Bool,
  happens : () -> Unit raise,
) -> Unit {
  let mut done = false
  self.device.after_each_change = () => {
    if !done && is_time() {
      done = true
      happens()
    }
  }
  ignore(synchronize(self.device, self.cloud, can_send=true, Report())) catch {
    CutOff => ()
    error => raise error
  }
  assert_true(done, msg="the moment never came")
}

///|
fn Scene::move_to(self : Scene, at : Int32, path : String) -> Unit raise {
  let id = self.ids[at]
  let (revision, text) = self.cloud.documents[id]
  self.cloud.documents[id] = (after(revision), text)
  self.cloud.paths[id] = @protocol.DocumentPath::parse(path)
}

///|
fn Scene::edit(self : Scene, at : Int32, text : String) -> Unit raise {
  let id = self.ids[at]
  self.cloud.documents[id] = (after(self.cloud.documents[id].0), Some(text))
}

///|
/// Path and text of a document in the cloud.
fn Scene::document(self : Scene, at : Int32) -> String {
  let id = self.ids[at]
  let path = self.cloud.paths.get(id).map_or("nowhere", path => path.value())
  "\{path}: \{self.cloud.documents[id].1.unwrap_or("deleted")}"
}

///|
fn Scene::files(self : Scene) -> Array[String] {
  let files = self.device.files
    .iter()
    .map(file => "\{file.0}: \{file.1}")
    .collect()
  files.sort_by((a, b) => a.lexical_compare(b))
  files
}

///|
fn cut_off() -> Unit raise {
  raise CutOff
}

///|
async test "a move that is cut short is not taken for a deletion" {
  for back in [false, true] {
    let scene = Scene::with_files([("a.md", "base")])
    scene.device.files["a.md"] = "draft"
    scene.move_to(0, "b.md")
    scene.sync_until(() => scene.device.files.contains("b.md"), cut_off)
    // Another file has the text that both sides last had.
    scene.device.files["x.md"] = "base"
    if back {
      scene.move_to(0, "a.md")
    }
    let path = if back { "a.md" } else { "b.md" }
    assert_eq(scene.sync(), "")
    assert_eq(scene.document(0), "\{path}: draft")
    assert_eq(scene.files(), ["\{path}: draft", "x.md: base"])
  }
}

///|
async test "a name for a moment never reaches the cloud" {
  let scene = Scene::with_files([("a.md", "one"), ("b.md", "two")])
  scene.move_to(0, "b.md")
  scene.move_to(1, "a.md")
  scene.sync_until(
    () => {
      scene.device.records
      .values()
      .any(document => document.path.has_suffix("-2.md"))
    },
    cut_off,
  )
  scene.move_to(1, "c.md")
  scene.move_to(0, "a.md")
  assert_eq(scene.sync(), "")
  assert_eq(scene.files(), ["a.md: one", "c.md: two"])
  assert_eq([scene.document(0), scene.document(1)], ["a.md: one", "c.md: two"])
}

///|
async test "documents that change places keep their edits" {
  let scene = Scene::with_files([("a.md", "1"), ("b.md", "2"), ("c.md", "3")])
  scene.device.files["a.md"] = "1, mine"
  scene.edit(1, "2, theirs")
  scene.move_to(0, "b.md")
  scene.move_to(1, "c.md")
  scene.move_to(2, "a.md")
  assert_eq(scene.sync(), "")
  assert_eq(scene.files(), ["a.md: 3", "b.md: 1, mine", "c.md: 2, theirs"])
  assert_eq(scene.document(0), "b.md: 1, mine")
}

///|
async test "a restored file does not take the place of another document" {
  let scene = Scene::with_files([("a.md", "one"), ("b.md", "two")])
  scene.device.files.clear()
  scene.move_to(1, "c.md")
  scene.move_to(0, "b.md")
  scene.edit(0, "one, edited")
  scene.sync_until(() => !scene.device.files.is_empty(), cut_off)
  assert_eq(scene.sync(), "")
  assert_eq(scene.document(0), "b.md: one, edited")
  assert_eq(scene.document(1), "nowhere: deleted")
  assert_eq(scene.files(), ["b.md: one, edited"])
  assert_eq(scene.device.copies, [("b.md", "two")])
}

///|
async test "a file that appears where another one goes is not overwritten" {
  let scene = Scene::with_files([("a.md", "one")])
  scene.move_to(0, "b.md")
  let is_moving = () => {
    scene.device.records.values().any(document => document.moving_to is Some(_))
  }
  scene.sync_until(is_moving, () => scene.device.files["b.md"] = "new")
  assert_eq(scene.files(), ["a.md: one", "b.md: new"])
  assert_eq(scene.sync(), "path_taken b.md")
  scene.device.files.remove("b.md")
  scene.device.files["c.md"] = "new"
  assert_eq(scene.sync(), "")
  assert_eq(scene.files(), ["b.md: one", "c.md: new"])
}

///|
async test "only the file that is in the way has to get another name" {
  let scene = Scene::with_files([("a.md", "one"), ("b.md", "two")])
  scene.device.files["c.md"] = "new"
  scene.move_to(1, "c.md")
  scene.move_to(0, "b.md")
  assert_eq(scene.sync(), "path_taken c.md")
  // The texts go on.
  scene.edit(0, "one, edited")
  assert_eq(scene.sync(), "path_taken c.md")
  assert_eq(scene.files(), ["a.md: one, edited", "b.md: two", "c.md: new"])
}

///|
async test "a device may move a document to where another one was" {
  let scene = Scene::with_files([("a.md", "one"), ("b.md", "two")])
  let files = scene.device.files
  files.clear()
  files["b.md"] = "two"
  files["x.md"] = "one"
  assert_eq(scene.sync(), "")
  assert_eq(scene.document(0), "x.md: one")
  // Two files get names that differ from each other only in case.
  files["B.md"] = "three"
  assert_eq(scene.sync(), "path_taken B.md")
}

///|
async test "a path that another document got first is not sent" {
  let scene = Scene::with_files([("a.md", "one"), ("b.md", "two")])
  scene.device.files.remove("a.md")
  scene.device.files["c.md"] = "one"
  scene.move_to(1, "c.md")
  assert_eq(scene.sync(), "path_taken c.md")
  assert_eq([scene.document(0), scene.document(1)], ["a.md: one", "c.md: two"])
  assert_eq(scene.files(), ["b.md: two", "c.md: one"])
}

///|
async test "a token that may only read follows moves and sends none" {
  let scene = Scene::with_files([
    ("a.md", "one"),
    ("b.md", "two"),
    ("c.md", "3"),
  ])
  scene.move_to(0, "n/a.md")
  scene.device.files.remove("b.md")
  scene.move_to(1, "n/b.md")
  scene.device.files.remove("c.md")
  scene.device.files["d.md"] = "3"
  assert_eq(
    scene.sync(can_send=false),
    "read_only_token b.md, read_only_token d.md",
  )
  assert_eq(scene.files(), ["d.md: 3", "n/a.md: one"])
  assert_eq(scene.document(2), "c.md: 3")
}

///|
async test "a place stays reserved for a document whose deletion cannot be sent" {
  let scene = Scene::with_files([("a.md", "one"), ("b.md", "two")])
  scene.device.files.remove("b.md")
  scene.move_to(1, "c.md")
  scene.move_to(0, "b.md")
  assert_eq(scene.sync(can_send=false), "read_only_token b.md")
  assert_eq(scene.files(), ["a.md: one"])
  assert_eq(scene.sync(), "")
  assert_eq(scene.files(), ["b.md: one"])
  assert_eq(scene.document(1), "nowhere: deleted")
}

///|
async test "a deleted document gives its place to the one that goes there" {
  let scene = Scene::with_files([("a.md", "one"), ("b.md", "two")])
  scene.cloud.documents[scene.ids[0]] = (revision(2), None)
  scene.cloud.paths.remove(scene.ids[0])
  scene.move_to(1, "a.md")
  assert_eq(scene.sync(), "")
  assert_eq(scene.files(), ["a.md: two"])
  assert_eq(scene.device.copies, [("a.md", "one")])
}

///|
/// Another device makes a document.
fn Scene::add(
  self : Scene,
  text : String,
  path? : String,
) -> @protocol.DocumentId raise {
  let id = @protocol.DocumentId::parse(new_id())
  self.cloud.documents[id] = (revision(1), Some(text))
  if path is Some(path) {
    self.cloud.paths[id] = @protocol.DocumentPath::parse(path)
  }
  self.ids.push(id)
  id
}

///|
async test "a file with the path and the text of a document is that document" {
  let text = "# A\n\none\ntwo\nthree"
  // Git brings what another device did, before the first sync.
  for moved in [text, "\{text}\nmore", "# all\n\nnew\n\ntext"] {
    let scene = Scene::with_files([("a.md", text)])
    scene.move_to(0, "x.md")
    scene.edit(0, moved)
    ignore(scene.add("\{text}\nfour", path="y.md"))
    scene.device.files.remove("a.md")
    scene.device.files["x.md"] = moved
    scene.device.files["y.md"] = "\{text}\nfour"
    assert_eq(scene.sync(), "")
    assert_eq(scene.files(), ["x.md: \{moved}", "y.md: \{text}\nfour"])
    assert_eq(scene.document(0), "x.md: \{moved}")
    assert_eq(scene.document(1), "y.md: \{text}\nfour")
    assert_eq(scene.device.copies, [])
  }
  // A person deletes one, and git brings another one that is like it.
  let scene = Scene::with_files([("a.md", text)])
  ignore(scene.add("\{text}\nfour", path="y.md"))
  scene.device.files.remove("a.md")
  scene.device.files["y.md"] = "\{text}\nfour"
  assert_eq(scene.sync(), "")
  assert_eq(scene.document(0), "nowhere: deleted")
  assert_eq(scene.document(1), "y.md: \{text}\nfour")
  // A person renames a file to a path that another device used meanwhile.
  let scene = Scene::with_files([("a.md", text)])
  ignore(scene.add("other", path="y.md"))
  scene.device.files.remove("a.md")
  scene.device.files["y.md"] = text
  assert_eq(scene.sync(), "path_taken y.md")
  assert_eq(scene.document(0), "a.md: \{text}")
}

///|
async test "a document with a path gets its file before one without" {
  let scene = Scene::with_files([("k.md", "keep")])
  ignore(scene.add("# p"))
  ignore(scene.add("# p", path="p.md"))
  scene.device.files["p.md"] = "# p"
  assert_eq(scene.sync(), "")
  assert_eq([scene.document(1), scene.document(2)], ["p-2.md: # p", "p.md: # p"])
}

///|
async test "documents that cannot change places are reported" {
  let files = [("a.md", "one"), ("b.md", "two")]
  for number in 2..<100 {
    files.push(("a-\{number}.md", "a \{number}"))
    files.push(("b-\{number}.md", "b \{number}"))
  }
  let scene = Scene::with_files(files)
  scene.move_to(0, "b.md")
  scene.move_to(1, "a.md")
  assert_eq(scene.sync(), "path_taken a.md, path_taken b.md")
}

///|
async test "a run that ends well leaves nothing for the next one" {
  // The file is restored, and goes to its new place at once.
  let restored = Scene::with_files([("a.md", "one")])
  restored.device.files.clear()
  restored.move_to(0, "b.md")
  restored.edit(0, "two")
  assert_eq(restored.sync(), "")
  assert_eq(restored.files(), ["b.md: two"])
  // Another device moves the document after the list was read.
  let moved = Scene::with_files([("a.md", "one")])
  moved.edit(0, "two")
  moved.cloud.after_each_change = () => {
    moved.cloud.after_each_change = () => ()
    moved.move_to(0, "b.md")
  }
  assert_eq(moved.sync(), "")
  assert_eq(moved.files(), ["b.md: two"])
  // A person puts a file there after the folder was read.
  let taken = Scene::with_files([("a.md", "one")])
  taken.move_to(0, "b.md")
  taken.cloud.after_each_change = () => {
    taken.cloud.after_each_change = () => ()
    taken.device.files["b.md"] = "new"
  }
  assert_eq(taken.sync(), "path_taken b.md")
}

///|
async test "documents with the longest names change places" {
  let (a, b) = ("\{"a".repeat(252)}.md", "\{"b".repeat(252)}.md")
  let scene = Scene::with_files([(a, "one"), (b, "two")])
  scene.move_to(0, b)
  scene.move_to(1, a)
  assert_eq(scene.sync(), "")
  assert_eq(scene.files(), ["\{a}: two", "\{b}: one"])
}

///|
async test "a document whose path cannot be sent is reported when it is in the way" {
  let scene = Scene::with_files([("a.md", "one"), ("b.md", "two")])
  scene.cloud.paths.remove(scene.ids[1])
  let document = scene.device.records[scene.ids[1]]
  scene.device.records[scene.ids[1]] = { ..document, agreed_path: None, }
  assert_eq(scene.sync(can_send=false), "")
  scene.move_to(0, "b.md")
  assert_eq(scene.sync(can_send=false), "path_taken b.md")
  // The same for a document that this folder does not have yet.
  scene.move_to(0, "a.md")
  ignore(scene.add("three", path="b.md"))
  assert_eq(scene.sync(can_send=false), "path_taken b.md")
}

///|
test "records from before documents had paths" {
  for
    record in (
      [
        (
          #|{"id":"a2000000-0000-4000-8000-000000000001","path":"a.md","agreed":{"revision":3,"text":"t"},"recoveries":[{"path":"a.recovery.md","before":"s"}]}
        ),
        (
          #|{"id":"a2000000-0000-4000-8000-000000000001","path":"a.md","sending":["Save","t",5],"recoveries":[]}
        ),
        (
          #|{"id":"a2000000-0000-4000-8000-000000000001","path":"a.md","agreed":{"revision":3,"text":"t"},"sending":"Delete","recoveries":[]}
        ),
      ] : Array[String]) {
    let document : Document = @json.from_json(@json.parse(record))
    assert_true(document is { agreed_path: None, moving_to: None, .. })
    assert_eq(@json.to_json(document), @json.parse(record))
  }
}
