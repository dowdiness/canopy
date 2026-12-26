///|
/// The folders this device syncs, and what it remembers about each.
pub struct SyncedFolders {
  priv base : String
}

///|
/// `None` when the environment does not say where data belongs. The XDG
/// specification says to ignore a relative XDG_DATA_HOME.
pub fn SyncedFolders::located(
  xdg_data_home~ : String?,
  home~ : String?,
) -> SyncedFolders? {
  match (xdg_data_home, home) {
    (Some(['/', ..] as data), _) => Some({ base: "\{data}/loomark/folders", })
    (_, Some(home)) if home != "" =>
      Some({ base: "\{home}/.local/share/loomark/folders", })
    _ => None
  }
}

///|
/// A folder that syncing was started for.
#derive(ToJson, FromJson)
priv struct SyncedFolder {
  path : String
  /// When the mark in the folder last changed in any way. A folder that was
  /// made again, or brought back from a backup, has a newer mark.
  marked_at : (Int64, Int32)
  /// Milliseconds since 1970.
  synced_at : Double?
}

///|
/// What a synced folder itself says. It never changes, so it can be kept in git.
#derive(Eq, ToJson, FromJson)
priv struct Mark {
  server : String
  account : @protocol.AccountId
}

///|
const MARK : String = ".loomark.json"

///|
/// Every synced folder, with the place of its records.
async fn SyncedFolders::all(
  self : SyncedFolders,
) -> Array[(SyncedFolder, String)] {
  guard @fs.exists(self.base) else { return [] }
  let folders = []
  for name in @fs.readdir(self.base, sort=true) {
    let records = "\{self.base}/\{name}"
    let path = "\{records}/folder.json"
    // The system may put files of its own here. Without `folder.json`, a start
    // was cut short.
    if @fs.kind(records, follow_symlink=false) is Directory && @fs.exists(path) {
      let folder : SyncedFolder = @json.from_json(
        @json.parse(@fs.read_file(path).text()),
      ) catch {
        error => raise records_unreadable(path, error)
      }
      folders.push((folder, records))
    }
  }
  folders
}

///|
fn is_inside(path : String, folder : String) -> Bool {
  path == folder || folder == "/" || path.has_prefix("\{folder}/")
}

///|
/// The synced folder that `path` is in.
async fn SyncedFolders::around(
  self : SyncedFolders,
  path : String,
) -> (SyncedFolder, String)? {
  self.all().iter().find_first(folder => is_inside(path, folder.0.path))
}

///|
/// One run at a time on this device.
async fn[X] SyncedFolders::take_turn(
  self : SyncedFolders,
  work : async () -> X,
) -> X {
  @fs.mkdir(self.base, permission=0o700, recursive=true, allow_exist=true)
  let folder = @fs.open(self.base, mode=ReadOnly)
  defer folder.close()
  folder.lock(Exclusive)
  work()
}

///|
async fn save(folder : SyncedFolder, records : String) -> Unit {
  @files.replace(
    "\{records}/folder.json",
    @json.to_json(folder).stringify(),
    permission=NEW_FILE_PERMISSION,
  )
  @files.settle(records)
}

///|
/// Begin to sync a folder, remembering nothing of an earlier time. So nothing
/// counts as deleted.
async fn SyncedFolders::start(
  self : SyncedFolders,
  path : String,
  mark : Mark,
) -> (SyncedFolder, String) {
  let earlier = self.all()
  for folder in earlier {
    let other = folder.0.path
    if other != path && (is_inside(path, other) || is_inside(other, path)) {
      raise failure(
        "nested_folder",
        "choose a folder that is neither inside this one nor around it",
        path=other,
      )
    }
  }
  let mark_path = "\{path}/\{MARK}"
  match read_mark(path) {
    Some(found) if found != mark => raise other_account(path)
    Some(_) => ()
    None =>
      @files.replace(
        mark_path,
        @json.to_json(mark).stringify(indent=2) + "\n",
        permission=0o644,
      )
  }
  @files.settle(path)
  let records = match
    earlier.iter().find_first(folder => folder.0.path == path) {
    Some((_, records)) => records
    None => "\{self.base}/\{new_id()}"
  }
  // Until the last step, the folder counts as one that was never started.
  @fs.remove("\{records}/folder.json", allow_missing=true)
  let documents = "\{records}/documents"
  @fs.mkdir(documents, permission=0o700, recursive=true, allow_exist=true)
  for name in @fs.readdir(documents) {
    @fs.remove("\{documents}/\{name}")
  }
  let folder = { path, marked_at: @fs.ctime(mark_path), synced_at: None, }
  save(folder, records)
  (folder, records)
}

///|
/// The mark of a folder, or `None` when it has none that can be understood.
async fn read_mark(folder : String) -> Mark? {
  Some(@json.from_json(@json.parse(@fs.read_file("\{folder}/\{MARK}").text()))) catch {
    _ => None
  }
}

///|
/// Refuse a folder that is not the one that was synced before: what is missing
/// there would count as deleted.
async fn SyncedFolder::check(self : SyncedFolder, mark : Mark) -> Unit {
  let same = read_mark(self.path) is Some(_) &&
    @fs.ctime("\{self.path}/\{MARK}") == self.marked_at
  guard same else {
    raise failure(
      "folder_remade",
      "the folder was made again, restored or changed from outside. Nothing was changed. Ask the person whether it is complete, then run \{start_command(self.path)}",
      path=self.path,
    )
  }
  guard read_mark(self.path) == Some(mark) else {
    raise other_account(self.path)
  }
}

///|
fn other_account(path : String) -> Failed {
  failure(
    "other_account",
    "this folder belongs to another account: ask the person to log in to that account, or to choose another folder",
    path~,
  )
}

///|
fn start_command(path : String) -> String {
  "loomark sync --start '\{path.replace_all(old="'", new="'\\''")}'"
}
