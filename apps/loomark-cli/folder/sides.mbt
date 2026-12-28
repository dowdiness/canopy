///|
/// What this device remembers about one document. It is kept as one record, so
/// that all of it changes, or goes, at once.
#derive(ToJson, FromJson)
priv struct Document {
  id : @protocol.DocumentId
  /// Where the file is.
  path : String
  /// Where the file is being moved to.
  moving_to : String?
  /// The path that both sides last had.
  agreed_path : @protocol.DocumentPath?
  /// Missing only while the cloud has not answered whether it took a new
  /// document.
  agreed : Agreed?
  /// A change whose answer has not arrived.
  sending : Sending?
  recoveries : Array[Recovery]
}

///|
/// Its JSON is in the records of folders, so the form of a case cannot change.
#derive(ToJson, FromJson)
priv enum Sending {
  Save(String, @protocol.ChangeTime)
  Delete
}

///|
fn Document::change(self : Document, sending : Sending) -> @protocol.Change {
  let base = match self.agreed {
    None => @protocol.BaseRevision::zero()
    Some({ revision, .. }) => @protocol.BaseRevision::from_saved(revision)
  }
  match (sending, self.agreed) {
    (Save(text, time), None) => Create(text, time, path=self.agreed_path)
    (Save(text, time), Some(_)) => Save(base, text, time)
    (Delete, _) => Delete(base)
  }
}

///|
/// What the file and the cloud last had in common.
#derive(Eq, ToJson, FromJson)
priv struct Agreed {
  revision : @protocol.SavedRevision
  text : String
}

///|
/// A file that keeps the local text of a document changed on both sides, and
/// the text from before the two parted.
#derive(ToJson, FromJson)
priv struct Recovery {
  path : String
  before : String
}

///|
priv enum FileState {
  Missing
  Text(String)
  /// There is something, but not a file whose text can be synced.
  Unusable(Obstacle)
}

///|
/// Why a document cannot be synced until somebody does something about it.
priv enum Obstacle {
  ReadOnlyToken
  CarriageReturn
  TooLarge
  NotUtf8
  NotAFile
  AFolder
  UnsupportedName
  PathTaken
}

///|
/// The Markdown files of a folder, by their path in it. What is ignored is not
/// even looked at.
priv struct Contents {
  ignored : Ignored
  /// In the order of their paths.
  texts : Map[String, String]
  /// Paths of files and folders that cannot be read as such, with the reason.
  unusable : Map[String, Obstacle]
}

///|
/// A path is missing only when nothing on the way to it hides it, as a link
/// does.
fn Contents::state_of(self : Contents, path : String) -> FileState {
  if self.texts.get(path) is Some(text) {
    return Text(text)
  }
  let names = path.split("/").to_array()
  for depth in 1..<=names.length() {
    let around = names[:depth].iter().map(name => name.to_owned()).join("/")
    if self.unusable.get(around) is Some(reason) &&
      (around == path || reason is NotAFile) {
      return Unusable(reason)
    }
  }
  Missing
}

///|
/// Files that belong to none of the documents yet.
fn Contents::unknown_files(
  self : Contents,
  documents : Array[Document],
) -> Map[String, String] {
  let known = @set.Set::from_iter(
    documents.iter().map(document => document.path),
  )
  self.texts.filter((path, _) => {
    !known.contains(path) && !@protocol.is_recovery(path)
  })
}

///|
/// Which of the documents have a file of another name now, by their place in the
/// array, and that name.
fn Contents::renamed(
  self : Contents,
  documents : Array[Document],
) -> Array[(Int32, String)] {
  let missing = []
  for at, document in documents {
    if document.agreed is Some({ text, .. }) &&
      !self.ignored.covers(document.path) &&
      self.state_of(document.path) is Missing {
      missing.push((at, document.path, text))
    }
  }
  find_renamed(missing, self.unknown_files(documents).iter().collect())
}

///|
/// The folder on this device, together with what the device remembers about it.
/// No method leaves a file or a record half written.
priv trait Folder {
  async fn contents(Self) -> Contents
  /// The names in a folder that ends in `/`, or in the synced folder for "".
  /// Also what is ignored.
  async fn names_in(Self, String) -> Array[String]
  /// Whether it is a folder, and no link to one.
  async fn is_folder(Self, String) -> Bool
  /// Whether the file has this text now. `None` stands for no file.
  async fn holds(Self, String, String?) -> Bool
  /// Write a file that must not exist yet. False when something has its name.
  async fn create(Self, String, String) -> Bool
  async fn replace(Self, String, String) -> Unit
  /// Move a file to a name that must not exist yet. False when something has it,
  /// or when the file is gone.
  async fn rename(Self, String, String) -> Bool
  async fn remove(Self, String) -> Unit
  /// Copy a text that is about to be deleted, and say where the copy is.
  async fn keep_copy(Self, String, String) -> String
  async fn documents(Self) -> Array[Document]
  async fn remember(Self, Document) -> Unit
  async fn forget(Self, @protocol.DocumentId) -> Unit
}

///|
priv trait Cloud {
  async fn list(Self) -> Array[@protocol.RemoteEntry]
  async fn open(Self, @protocol.DocumentId) -> @protocol.RemoteDocument
  /// The new revision, or `None` when the document changed in the meantime.
  async fn send(Self, @protocol.DocumentId, @protocol.Operation) -> @protocol.SavedRevision?
}
