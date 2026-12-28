///|
/// Why a command could not finish, in the shape every failure has.
pub(all) suberror Failed {
  Failed(Map[String, Json])
}

///|
fn failure(
  code : String,
  next : String,
  retryable~ : Bool = false,
  path? : String,
  detail? : String,
) -> Failed {
  let error : Map[String, Json] = {
    "code": Json(code),
    "retryable": Json(retryable),
    "next": Json(next),
  }
  if path is Some(path) {
    error["path"] = Json(path)
  }
  if detail is Some(detail) {
    error["detail"] = Json(detail)
  }
  Failed(error)
}

///|
fn Report::found(self : Report) -> Map[String, Json] {
  let found : Map[String, Json] = Map([])
  if !self.sent.is_empty() {
    found["sent"] = Json(self.sent)
  }
  if !self.received.is_empty() {
    found["received"] = Json(self.received)
  }
  if !self.moved.is_empty() {
    found["moved"] = Json(self.moved)
  }
  if !self.deleted.is_empty() {
    found["deleted"] = Json(self.deleted)
  }
  if !self.attention.is_empty() {
    found["attention"] = Json(self.attention)
  }
  found
}

///|
fn Pass::report_deletion(
  self : Pass,
  path : String,
  side : String,
  copy : String?,
) -> Unit {
  let deletion : Map[String, Json] = { "path": Json(path), "in": Json(side) }
  if copy is Some(copy) {
    deletion["copy"] = Json(copy)
  }
  self.report.deleted.push(Json::object(deletion))
}

///|
fn Pass::report_move(
  self : Pass,
  from : String,
  to : String,
  side : String,
) -> Unit {
  self.report.moved.push({
    "from": Json(from),
    "to": Json(to),
    "in": Json(side),
  })
}

///|
fn Obstacle::code(self : Obstacle) -> String {
  match self {
    ReadOnlyToken => "read_only_token"
    CarriageReturn => "carriage_return"
    TooLarge => "too_large"
    NotUtf8 => "not_utf8"
    NotAFile => "not_a_file"
    AFolder => "a_folder"
    UnsupportedName => "unsupported_name"
    PathTaken => "path_taken"
  }
}

///|
/// What removes the obstacle.
fn Obstacle::next(self : Obstacle) -> String {
  match self {
    ReadOnlyToken =>
      "this token may not change the cloud: ask the person to log in with a read_write token"
    CarriageReturn => "save the file with LF line endings"
    TooLarge => "make the file smaller than 1 MiB, or split it"
    NotUtf8 => "save the file as UTF-8"
    NotAFile | AFolder =>
      "put an ordinary file back at this path, or add it to .loomarkignore"
    UnsupportedName =>
      "give the file a shorter name, without \\, control characters or .recovery at its end"
    PathTaken =>
      "another document of the account has this path: give the file here another name, or delete it if it is only a copy"
  }
}

///|
fn Pass::ask_about(self : Pass, path : String, obstacle : Obstacle) -> Unit {
  let asked : Json = {
    "code": Json(obstacle.code()),
    "path": Json(path),
    "next": Json(obstacle.next()),
  }
  if !self.report.attention.contains(asked) {
    self.report.attention.push(asked)
  }
}

///|
/// Files that nobody can sync as they are, although they belong to no document.
fn Pass::report_unreadable(self : Pass) -> Unit {
  for path, reason in self.contents.unusable {
    if reason is NotUtf8 &&
      !self.documents.values().any(document => document.path == path) {
      self.ask_about(path, reason)
    }
  }
}

///|
/// Every Recovery that is left, until somebody deletes it.
fn Pass::report_recoveries(self : Pass) -> Unit {
  for recovery in self.contents.texts.keys() {
    if @protocol.is_recovery(recovery) {
      self.report.attention.push(
        Conflict::of(recovery, self.contents, self.documents.values().collect()).describe(),
      )
    }
  }
}

///|
/// A Recovery that is left, and what it still has to give to its document.
priv struct Conflict {
  recovery : String
  /// The path of the document, and the changes as old and new text. They need
  /// the text from before the two sides parted. Without it, a person has to
  /// compare the two files.
  missing : (String, Array[(String, String)])?
}

///|
fn Conflict::of(
  recovery : String,
  contents : Contents,
  documents : Array[Document],
) -> Conflict {
  for document in documents {
    if document.agreed is Some(agreed) &&
      document.recoveries.iter().find_first(kept => kept.path == recovery)
      is Some({ before, .. }) {
      let text_of = (path, otherwise) => {
        contents.texts.get(path).unwrap_or(otherwise)
      }
      let changes = missing_changes(
        before~,
        recovery=text_of(recovery, before),
        current=text_of(document.path, agreed.text),
      )
      return { recovery, missing: Some((document.path, changes)), }
    }
  }
  { recovery, missing: None, }
}

///|
fn describe_changes(changes : Array[(String, String)]) -> Json {
  Json::array(
    changes.map(change => { "old": Json(change.0), "new": Json(change.1) }),
  )
}

///|
fn Conflict::describe(self : Conflict) -> Json {
  let recovery = self.recovery
  match self.missing {
    Some((path, changes)) =>
      {
        "code": "conflict",
        "path": Json(path),
        "recovery": Json(recovery),
        "changes": describe_changes(changes),
        "next": Json(
          "merge \{recovery} into \{path}, delete \{recovery}, then run loomark sync",
        ),
      }
    None =>
      {
        "code": "conflict",
        "recovery": Json(recovery),
        "next": Json(
          "compare \{recovery} with the document it came from, move over what is missing there, then delete \{recovery}",
        ),
      }
  }
}

///|
fn document_lost(id : @protocol.DocumentId) -> Failed {
  failure(
    "unexpected_reply",
    "the server no longer knows a synced document: check the address, or update loomark",
    detail=id.value(),
  )
}

///|
fn new_id() -> String raise {
  guard @env.rand(16) is Some(random) else { fail("no random numbers") }
  @uuid.from_bytes(random).as_version(V4).to_string()
}

///|
fn now() -> @protocol.ChangeTime raise {
  @protocol.ChangeTime::parse(@env.now().to_double())
}
