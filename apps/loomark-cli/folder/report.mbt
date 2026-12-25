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
/// A document that cannot be synced until somebody does something about it.
fn Pass::ask_about(self : Pass, path : String, reason : String) -> Unit {
  let next = match reason {
    "read_only_token" =>
      "this token may not change the cloud: ask the person to log in with a read_write token"
    "carriage_return" => "save the file with LF line endings"
    "too_large" => "make the file smaller than 1 MiB, or split it"
    "not_utf8" => "save the file as UTF-8"
    "every_name_ignored" =>
      "change .loomarkignore so that the document can have a file"
    _ => "put an ordinary file back at this path, or add it to .loomarkignore"
  }
  self.report.attention.push({
    "code": Json(reason),
    "path": Json(path),
    "next": Json(next),
  })
}

///|
/// Files that nobody can sync as they are, although they belong to no document.
fn Pass::report_unreadable(self : Pass) -> Unit {
  for path, reason in self.contents.unusable {
    if reason == "not_utf8" &&
      !self.documents.values().any(document => document.path == path) {
      self.ask_about(path, reason)
    }
  }
}

///|
/// Every Recovery that is left, until somebody deletes it.
fn Pass::report_recoveries(self : Pass) -> Unit {
  for recovery in self.contents.texts.keys() {
    if is_recovery(recovery) {
      self.report.attention.push(
        describe_recovery(recovery, self.contents, self.documents.values()),
      )
    }
  }
}

///|
/// `changes` need the text from before the two sides parted. Without it, a
/// person has to compare the two files.
fn describe_recovery(
  recovery : String,
  contents : Contents,
  documents : Iter[Document],
) -> Json {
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
      return {
        "code": "conflict",
        "path": Json(document.path),
        "recovery": Json(recovery),
        "changes": Json::array(
          changes.map(change => { "old": Json(change.0), "new": Json(change.1) }),
        ),
        "next": Json(
          "merge \{recovery} into \{document.path}, delete \{recovery}, then run loomark sync",
        ),
      }
    }
  }
  {
    "code": "conflict",
    "recovery": Json(recovery),
    "next": Json(
      "compare \{recovery} with the document it came from, move over what is missing there, then delete \{recovery}",
    ),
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
