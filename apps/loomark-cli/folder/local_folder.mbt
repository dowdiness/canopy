///|
/// A folder on this device, and where the device remembers its documents.
priv struct LocalFolder {
  path : String
  records : String
}

///|
const NEW_FILE_PERMISSION : Int32 = 0o600

///|
fn LocalFolder::full(self : LocalFolder, path : String) -> String {
  "\{self.path}/\{path}"
}

///|
fn LocalFolder::record(self : LocalFolder, id : @protocol.DocumentId) -> String {
  "\{self.records}/documents/\{id.value()}.json"
}

///|
fn folder_of(path : String) -> String {
  match path.rev_find("/") {
    Some(at) if at > 0 => path[:at].to_owned()
    _ => "/"
  }
}

///|
impl Folder for LocalFolder with fn contents(self) {
  let contents = Contents::{
    ignored: self.ignored(),
    texts: Map([]),
    unusable: Map([]),
  }
  self.explore("", contents) catch {
    @os_error.OSError(_) as error =>
      raise failure(
        "unreadable_folder",
        "nothing was changed: make everything in the folder readable, then run loomark sync again",
        path=self.path,
        detail=error.to_string(),
      )
    error => raise error
  }
  contents
}

///|
async fn LocalFolder::ignored(self : LocalFolder) -> Ignored {
  let path = self.full(".loomarkignore")
  let text = @fs.read_file(path).text() catch {
    @os_error.OSError(_) as error if error.is_ENOENT() => ""
    error =>
      raise failure(
        "unreadable_ignore_file",
        "make the file readable UTF-8 text",
        path~,
        detail=@debug.to_string(error),
      )
  }
  Ignored::parse(text) catch {
    UnsupportedPattern(line~, pattern~) =>
      raise failure(
        "unsupported_pattern",
        "write the pattern with names, *, ** and a / at the end only",
        path~,
        detail="line \{line}: \{pattern}",
      )
  }
}

///|
/// Hidden names are left alone, and links are not followed. What disappears
/// while it is read is missing.
async fn LocalFolder::explore(
  self : LocalFolder,
  inside : String,
  contents : Contents,
) -> Unit {
  let names = @fs.readdir(self.full(inside), include_hidden=false)
  names.sort_by((a, b) => a.lexical_compare(b))
  for name in names {
    let path = "\{inside}\{name}"
    let is_note = name.has_suffix(".md")
    if contents.ignored.covers(path) {
      continue
    }
    try {
      match @fs.kind(self.full(path), follow_symlink=false) {
        Directory => {
          if is_note {
            contents.unusable[path] = AFolder
          }
          if !contents.ignored.covers("\{path}/") {
            self.explore("\{path}/", contents)
          }
        }
        Regular =>
          if is_note {
            let bytes = @fs.read_file(self.full(path)).binary()
            contents.texts[path] = @utf8.decode(bytes) catch {
              _ => {
                contents.unusable[path] = NotUtf8
                continue
              }
            }
          }
        _ => contents.unusable[path] = NotAFile
      }
    } catch {
      @os_error.OSError(_) as error if error.is_ENOENT() => ()
      error => raise error
    }
  }
}

///|
impl Folder for LocalFolder with fn holds(self, path, text) {
  try {
    guard @fs.kind(self.full(path), follow_symlink=false) is Regular else {
      return false
    }
    text is Some(text) &&
    @fs.read_file(self.full(path)).binary() == @utf8.encode(text)
  } catch {
    @os_error.OSError(_) as error if error.is_ENOENT() || error.is_ENOTDIR() =>
      text is None
    error => raise error
  }
}

///|
impl Folder for LocalFolder with fn create(self, path, text) {
  let path = self.full(path)
  @fs.mkdir(folder_of(path), permission=0o700, recursive=true, allow_exist=true)
  let created = @files.create(path, text, permission=NEW_FILE_PERMISSION)
  if created {
    @files.settle(folder_of(path))
  }
  created
}

///|
impl Folder for LocalFolder with fn replace(self, path, text) {
  let path = self.full(path)
  @files.rewrite(path, text)
  @files.settle(folder_of(path))
}

///|
impl Folder for LocalFolder with fn names_in(self, inside) {
  @fs.readdir(self.full(inside), include_hidden=false)
}

///|
impl Folder for LocalFolder with fn is_folder(self, path) {
  @fs.kind(self.full(path), follow_symlink=false) is Directory
}

///|
impl Folder for LocalFolder with fn rename(self, from, to) {
  let (from, to) = (self.full(from), self.full(to))
  @fs.mkdir(folder_of(to), permission=0o700, recursive=true, allow_exist=true)
  @fs.rename(from, to, replace=false) catch {
    @os_error.OSError(_) as error if error.is_EEXIST() || error.is_ENOENT() =>
      return false
    error => raise error
  }
  @files.settle(folder_of(to))
  @files.settle(folder_of(from))
  true
}

///|
impl Folder for LocalFolder with fn remove(self, path) {
  let path = self.full(path)
  @fs.remove(path)
  @files.settle(folder_of(path))
}

///|
impl Folder for LocalFolder with fn keep_copy(self, path, text) {
  let name = path[path.rev_find("/").map_or(0, at => at + 1):]
  let folder = "\{self.records}/trash/\{new_id()}"
  @fs.mkdir(folder, permission=0o700, recursive=true, allow_exist=true)
  let copy = "\{folder}/\{name}"
  @files.replace(copy, text, permission=NEW_FILE_PERMISSION)
  @files.settle(folder)
  @files.settle(folder_of(folder))
  copy
}

///|
impl Folder for LocalFolder with fn documents(self) {
  let folder = "\{self.records}/documents"
  let documents = []
  let names = @fs.readdir(folder, sort=true) catch {
    error => raise records_unreadable(folder, error)
  }
  for name in names {
    // What an interrupted write left has another ending.
    if name.has_suffix(".json") {
      let path = "\{folder}/\{name}"
      let document : Document = @json.from_json(
        @json.parse(@fs.read_file(path).text()),
      ) catch {
        error => raise records_unreadable(path, error)
      }
      documents.push(document)
    }
  }
  documents
}

///|
impl Folder for LocalFolder with fn remember(self, document) {
  let path = self.record(document.id)
  @files.replace(
    path,
    @json.to_json(document).stringify(),
    permission=NEW_FILE_PERMISSION,
  )
  @files.settle(folder_of(path))
}

///|
impl Folder for LocalFolder with fn forget(self, id) {
  let path = self.record(id)
  @fs.remove(path)
  @files.settle(folder_of(path))
}

///|
fn records_unreadable(path : String, error : Error) -> Failed {
  failure(
    "records_unreadable",
    "what this device remembers about the folder is damaged: ask the person whether to begin again with `loomark sync --start <folder>`, which deletes nothing",
    path~,
    detail=@debug.to_string(error),
  )
}
