///|
/// What a run did, and what it leaves to a person. It is filled while the run
/// goes on, so that it tells the truth when the run is cut short.
priv struct Report {
  sent : Array[String]
  received : Array[String]
  deleted : Array[Json]
  attention : Array[Json]
}

///|
fn Report::Report() -> Report {
  { sent: [], received: [], deleted: [], attention: [], }
}

///|
/// One pass over a folder and an account.
priv struct Pass {
  folder : &Folder
  cloud : &Cloud
  /// Whether the token allows changes in the cloud.
  can_send : Bool
  report : Report
  contents : Contents
  documents : Map[@protocol.DocumentId, Document]
  /// Something changed while it was compared, so another pass is needed.
  mut outdated : Bool
}

///|
/// Make the folder and the account the same. False when they kept changing.
async fn synchronize(
  folder : &Folder,
  cloud : &Cloud,
  can_send~ : Bool,
  report : Report,
) -> Bool {
  for _ in 0..<2 {
    report.attention.clear()
    let pass = Pass::{
      folder,
      cloud,
      can_send,
      report,
      contents: folder.contents(),
      documents: Map::from_iter(
        folder.documents().iter().map(document => (document.id, document)),
      ),
      outdated: false,
    }
    pass.run()
    if !pass.outdated {
      return true
    }
  }
  false
}

///|
async fn Pass::run(self : Pass) -> Unit {
  if self.can_send {
    for document in self.documents.values().collect() {
      if document.sending is Some(change) {
        if self.may_have_arrived(document.id, change) {
          self.deliver(document, change, copy=None)
        } else {
          self.withdraw(document)
        }
      }
    }
  }
  let listed = Map::from_iter(
    self.cloud.list().iter().map(entry => (entry.document_id(), entry)),
  )
  self.follow_renames()
  for document in self.documents.values().collect() {
    self.sync_linked(document, listed)
  }
  let waiting = self.unknown_files()
  let unlinked = listed
    .values()
    .filter(entry => {
      entry is Present(id, _, _, _) && !self.documents.contains(id)
    })
    .collect()
  for entries in unlinked.chunks(8) {
    let texts = @async.all(
      entries.map(entry => () => self.cloud.open(entry.document_id())),
    )
    for i, entry in entries {
      if texts[i] is Present(revision, text, _) {
        self.take(entry.document_id(), { revision, text, }, waiting)
      }
    }
  }
  for path, text in waiting {
    self.send_new(path, text)
  }
  self.report_unreadable()
  self.report_recoveries()
}

///|
/// Files that belong to no document yet.
fn Pass::unknown_files(self : Pass) -> Map[String, String] {
  let known = @set.Set::from_iter(
    self.documents.values().map(document => document.path),
  )
  self.contents.texts.filter((path, _) => {
    !known.contains(path) && !is_recovery(path)
  })
}

///|
async fn Pass::remember(self : Pass, document : Document) -> Unit {
  self.folder.remember(document)
  self.documents[document.id] = document
}

///|
async fn Pass::forget(self : Pass, document : Document) -> Unit {
  self.folder.forget(document.id)
  self.documents.remove(document.id)
}

///|
/// Whether the cloud may have taken a change whose answer never came. If the
/// document is as it was before, the cloud has not. The change must not be sent
/// again then, because the file may be another by now.
async fn Pass::may_have_arrived(
  self : Pass,
  id : @protocol.DocumentId,
  change : @protocol.PendingOp,
) -> Bool {
  let base = change.base_revision.value()
  match self.cloud.open(id) {
    Missing => if base == 0.0 { false } else { raise document_lost(id) }
    Present(revision, _, _) | Deleted(revision) => revision.value() != base
  }
}

///|
/// Forget a change that the cloud did not take.
async fn Pass::withdraw(self : Pass, document : Document) -> Unit {
  if document.agreed is None {
    self.forget(document)
  } else {
    self.remember({ ..document, sending: None, })
  }
}

///|
/// Send a change that is already remembered, and remember the answer.
async fn Pass::deliver(
  self : Pass,
  document : Document,
  change : @protocol.PendingOp,
  copy~ : String?,
) -> Unit {
  let answer = self.cloud.send(document.id, change) catch {
    @account.Failed(problem) => {
      // The server may refuse just this document.
      let error = problem.explain()
      error["path"] = Json(document.path)
      raise Failed(error)
    }
    error => raise error
  }
  guard answer is Some(revision) else {
    self.outdated = true
    return self.withdraw(document)
  }
  match change.content {
    Save(text, _) => {
      self.remember({
        ..document,
        agreed: Some({ revision, text, }),
        sending: None,
      })
      self.report.sent.push(document.path)
    }
    Delete => {
      self.forget(document)
      self.report_deletion(document.path, "cloud", copy)
    }
  }
}

///|
async fn Pass::send(
  self : Pass,
  document : Document,
  content : @protocol.PendingContent,
  copy? : String,
) -> Unit {
  let base_revision = match document.agreed {
    None => @protocol.BaseRevision::zero()
    Some({ revision, .. }) =>
      @protocol.BaseRevision::from_saved(revision).unwrap()
  }
  let change : @protocol.PendingOp = {
    id: @protocol.OperationId::parse(new_id()),
    base_revision,
    content,
  }
  let document = { ..document, sending: Some(change), }
  self.remember(document)
  self.deliver(document, change, copy~)
}

///|
async fn Pass::follow_renames(self : Pass) -> Unit {
  let missing = self.documents
    .values()
    .filter_map(document => {
      if document.agreed is Some({ text, .. }) &&
        !self.contents.ignored.covers(document.path) &&
        self.contents.state_of(document.path) is Missing {
        Some((document.id, document.path, text))
      } else {
        None
      }
    })
    .collect()
  let unknown = self.unknown_files()
  for pair in find_renamed(missing, unknown.iter().collect()) {
    let (id, path) = pair
    guard self.documents.get(id) is Some(document) &&
      document.agreed is Some({ text, .. }) else {
      continue
    }
    // It may be another document after all.
    if unknown.get(path) != Some(text) {
      ignore(self.folder.keep_copy(document.path, text))
    }
    self.remember({ ..document, path, })
  }
}

///|
async fn Pass::sync_linked(
  self : Pass,
  document : Document,
  listed : Map[@protocol.DocumentId, @protocol.RemoteEntry],
) -> Unit {
  let path = document.path
  if self.contents.ignored.covers(path) {
    return
  }
  let kept = document.recoveries.filter(recovery => {
    !(self.contents.state_of(recovery.path) is Missing)
  })
  let settled = kept.length() < document.recoveries.length()
  let document = { ..document, recoveries: kept, }
  let file = match self.contents.state_of(path) {
    Missing => None
    Text(text) => Some(text)
    Unusable(reason) => return self.ask_about(path, reason)
  }
  // Only a token that may not send leaves a change waiting.
  guard document is { agreed: Some(agreed), sending: None, .. } else {
    return self.ask_about(path, "read_only_token")
  }
  let cloud = self.look_up(document.id, agreed, listed)
  let text = cloud.map(cloud => cloud.text)
  match decide(file~, agreed=agreed.text, cloud=text) {
    Nothing | Agree =>
      if cloud != Some(agreed) || settled {
        self.remember({ ..document, agreed: cloud, })
      }
    Receive => self.receive(document, file, cloud.unwrap())
    KeepBoth => {
      let recovery = self.keep_recovery(path, file.unwrap())
      let recoveries = [
        ..document.recoveries.filter(other => other.path != recovery),
        { path: recovery, before: agreed.text, },
      ]
      self.receive({ ..document, recoveries, }, file, cloud.unwrap())
    }
    Send | DeleteInCloud if !self.can_send =>
      self.ask_about(path, "read_only_token")
    Send => {
      let text = file.unwrap()
      match unsendable(text) {
        Some(reason) => self.ask_about(path, reason)
        None =>
          // The text went back to an earlier one if the revision differs.
          self.send({ ..document, agreed: cloud, }, Save(text, now()))
      }
    }
    DeleteInCloud =>
      if self.folder.holds(path, None) {
        let copy = self.folder.keep_copy(path, agreed.text)
        self.send({ ..document, agreed: cloud, }, Delete, copy~)
      } else {
        self.outdated = true
      }
    DeleteFile => {
      let copy = self.folder.keep_copy(path, agreed.text)
      if self.folder.holds(path, file) {
        self.folder.remove(path)
        self.contents.texts.remove(path)
        self.forget(document)
        self.report_deletion(path, "folder", Some(copy))
      } else {
        self.outdated = true
      }
    }
    Unlink => self.forget(document)
  }
}

///|
/// The text in the cloud now, or `None` when the document was deleted there.
/// The cloud never drops a document without saying so.
async fn Pass::look_up(
  self : Pass,
  id : @protocol.DocumentId,
  agreed : Agreed,
  listed : Map[@protocol.DocumentId, @protocol.RemoteEntry],
) -> Agreed? {
  match listed.get(id) {
    Some(Deleted(_, _)) => None
    Some(Present(_, revision, _, _)) if revision == agreed.revision =>
      Some(agreed)
    _ =>
      match self.cloud.open(id) {
        Present(revision, text, _) => Some({ revision, text, })
        Deleted(_) => None
        Missing => raise document_lost(id)
      }
  }
}

///|
/// Write the cloud text over the text that was compared with it, unless a
/// person changed the file since.
async fn Pass::receive(
  self : Pass,
  document : Document,
  file : String?,
  cloud : Agreed,
) -> Unit {
  let written = match file {
    None => self.folder.create(document.path, cloud.text)
    Some(_) => {
      let unchanged = self.folder.holds(document.path, file)
      if unchanged {
        self.folder.replace(document.path, cloud.text)
      }
      unchanged
    }
  }
  if written {
    self.contents.texts[document.path] = cloud.text
    self.remember({ ..document, agreed: Some(cloud), })
    self.report.received.push(document.path)
  } else {
    self.outdated = true
  }
}

///|
/// Keep the local text in a file of its own. A run that was cut short may have
/// done so already.
async fn Pass::keep_recovery(
  self : Pass,
  path : String,
  text : String,
) -> String {
  for number = 1; ; number = number + 1 {
    let recovery = recovery_path(path, number)
    if self.contents.texts.get(recovery) == Some(text) {
      return recovery
    }
    if self.folder.create(recovery, text) {
      self.contents.texts[recovery] = text
      return recovery
    }
  }
}

///|
/// Link a cloud document to a file that already has its text, or write one. The
/// file comes first: if the run ends here, the next one links it.
async fn Pass::take(
  self : Pass,
  id : @protocol.DocumentId,
  cloud : Agreed,
  waiting : Map[String, String],
) -> Unit {
  let link = path => {
    self.remember({
      id,
      path,
      agreed: Some(cloud),
      sending: None,
      recoveries: [],
    })
  }
  if waiting.iter().find_first(file => file.1 == cloud.text) is Some((path, _)) {
    waiting.remove(path)
    return link(path)
  }
  let base = base_name(heading(cloud.text))
  let taken = @set.Set::from_iter(
    self.documents.values().map(document => document.path.to_lower()),
  )
  for number = 1, ignored = 0; ignored < 100; number = number + 1 {
    let path = numbered(base, number)
    if self.contents.ignored.covers(path) {
      continue number + 1, ignored + 1
    }
    if !taken.contains(path.to_lower()) && self.folder.create(path, cloud.text) {
      link(path)
      self.report.received.push(path)
      return
    }
  }
  self.ask_about(numbered(base, 1), "every_name_ignored")
}

///|
async fn Pass::send_new(self : Pass, path : String, text : String) -> Unit {
  let reason = if self.can_send {
    unsendable(text)
  } else {
    Some("read_only_token")
  }
  if reason is Some(reason) {
    return self.ask_about(path, reason)
  }
  let document = {
    id: @protocol.DocumentId::parse(new_id()),
    path,
    agreed: None,
    sending: None,
    recoveries: [],
  }
  self.send(document, Save(text, now()))
}

///|
/// Why the cloud would not take this text as it is.
fn unsendable(text : String) -> String? {
  if text.contains("\r") {
    Some("carriage_return")
  } else if @utf8.encode(text).length() > @protocol.MAX_TEXT_BYTES {
    Some("too_large")
  } else {
    None
  }
}
