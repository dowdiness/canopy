///|
/// What a run did, and what it leaves to a person. It is filled while the run
/// goes on, so that it tells the truth when the run is cut short.
priv struct Report {
  sent : Array[String]
  received : Array[String]
  moved : Array[Json]
  deleted : Array[Json]
  attention : Array[Json]
}

///|
fn Report::Report() -> Report {
  { sent: [], received: [], moved: [], deleted: [], attention: [], }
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
  /// Everything in the cloud, also what this pass changed there.
  listed : Map[@protocol.DocumentId, Listed]
  /// The files that `open_ring` moved, and where they were.
  parked : Map[@protocol.DocumentId, String]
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
      listed: Map([]),
      parked: Map([]),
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
  for document in self.documents.values().collect() {
    if document.moving_to is Some(_) {
      self.remember(self.folder.finish_move(document))
    }
  }
  for document in self.documents.values().collect() {
    if document.sending is Some(change) {
      self.settle(document, change)
    }
  }
  for entry in self.cloud.list() {
    self.listed[entry.document_id()] = match entry {
      Present(_, revision, _, _, path~) => Live(revision, path)
      Deleted(_, _) => Gone
    }
  }
  self.link_exact_files()
  self.follow_renames()
  // Deletions first: they free the places that other documents may go to.
  for document in self.documents.values().collect() {
    if !self.contents.ignored.covers(document.path) &&
      !self.is_on_both_sides(document) {
      self.sync_text(document)
    }
  }
  let on_both_sides = self.documents
    .values()
    .filter(document => {
      !self.contents.ignored.covers(document.path) &&
      self.is_on_both_sides(document)
    })
    .map(document => document.id)
    .collect()
  self.agree_on_paths(on_both_sides)
  for id in on_both_sides {
    // What moved may be ignored now.
    if !self.contents.ignored.covers(self.documents[id].path) {
      self.sync_text(self.documents[id])
    }
  }
  self.receive_unlinked()
  for path, text in self.unlinked_files() {
    self.send_new(path, text)
  }
  self.report_unreadable()
  self.report_recoveries()
}

///|
fn Pass::is_on_both_sides(self : Pass, document : Document) -> Bool {
  self.contents.state_of(document.path) is Text(_) &&
  self.listed.get(document.id) is Some(Live(_, _))
}

///|
fn Pass::unlinked_files(self : Pass) -> Map[String, String] {
  self.contents.unknown_files(self.documents.values().collect())
}

///|
/// Documents without a path come last, because they get a name that no other
/// one has.
async fn Pass::receive_unlinked(self : Pass) -> Unit {
  let with_path = []
  let without_path = []
  for id, listed in self.listed {
    if listed is Live(_, path) && !self.documents.contains(id) {
      if path is Some(_) {
        with_path.push(id)
      } else {
        without_path.push(id)
      }
    }
  }
  for ids in [with_path, without_path] {
    for some in ids.chunks(8) {
      let answers = @async.all(some.map(id => () => self.cloud.open(id)))
      for i, id in some {
        if answers[i] is Present(revision, text, _, path~) &&
          path == self.path_in_cloud(id) {
          self.listed[id] = Live(revision, path)
          let cloud = { revision, text, }
          match path {
            Some(path) => self.take_at(id, path, cloud)
            None => self.take(id, cloud)
          }
        } else {
          self.outdated = true
        }
      }
    }
  }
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
/// Find out what became of a change whose answer never came. It is not sent
/// again: the file may be another by now, or the server may refuse the change
/// every time.
async fn Pass::settle(
  self : Pass,
  document : Document,
  change : Sending,
) -> Unit {
  match (self.cloud.open(document.id), document.agreed, change) {
    (Missing, None, _) => self.forget(document)
    (Missing, Some(_), _) => raise document_lost(document.id)
    // Only this device knew the document, so its first text is the one sent.
    (_, None, Save(text, _)) =>
      self.sent(document, {
        revision: @protocol.SavedRevision::parse(1.0),
        text,
      })
    (Present(revision, current, _, ..), _, Save(text, _)) if current == text =>
      self.sent(document, { revision, text, })
    (Deleted(_), _, Delete) => self.deleted_in_cloud(document, None)
    // Either it did not arrive, or somebody changed the document after it.
    _ => self.remember({ ..document, sending: None, })
  }
}

///|
async fn Pass::sent(self : Pass, document : Document, agreed : Agreed) -> Unit {
  self.remember({ ..document, agreed: Some(agreed), sending: None, })
  self.report.sent.push(document.path)
}

///|
async fn Pass::deleted_in_cloud(
  self : Pass,
  document : Document,
  copy : String?,
) -> Unit {
  self.forget(document)
  self.listed[document.id] = Gone
  self.report_deletion(document.path, "cloud", copy)
}

///|
/// The change is remembered first, in case its answer never comes.
async fn Pass::send(
  self : Pass,
  document : Document,
  sending : Sending,
  copy? : String,
) -> Unit {
  self.remember({ ..document, sending: Some(sending), })
  let answer = self.cloud.send(document.id, {
    id: @protocol.OperationId::parse(new_id()),
    change: document.change(sending),
  }) catch {
    @account.Failed(problem) => {
      // The server may refuse just this document.
      let error = problem.explain()
      error["path"] = Json(document.path)
      raise Failed(error)
    }
    error => raise error
  }
  match (answer, sending) {
    (Some(revision), Save(text, _)) => self.sent(document, { revision, text, })
    (Some(_), Delete) => self.deleted_in_cloud(document, copy)
    // The next pass finds out what is there instead.
    (None, _) => self.outdated = true
  }
}

///|
/// A file with the path and the text that a document has in the cloud is that
/// document. Something else, such as git, may have brought it. Without this, a
/// document whose file is gone could take it for its own under a new name.
async fn Pass::link_exact_files(self : Pass) -> Unit {
  let is_gone = (document : Document) => {
    self.contents.state_of(document.path) is Missing &&
    !self.contents.ignored.covers(document.path)
  }
  guard self.documents.values().any(is_gone) else { return }
  for place, text in self.unlinked_files() {
    guard path_of_file(place) is Some(path) &&
      self.owner(path) is Some(id) &&
      self.documents.get(id).map_or(true, is_gone) &&
      self.cloud.open(id) is Present(revision, current, _, path=Some(now)) &&
      now == path &&
      current == text else {
      continue
    }
    let recoveries = self.documents
      .get(id)
      .map_or([], known => known.recoveries)
    let agreed = Some({ revision, text, })
    self.remember({
      ..Document::linked(id, place, agreed~, agreed_path=Some(path)),
      recoveries,
    })
  }
}

///|
async fn Pass::follow_renames(self : Pass) -> Unit {
  let documents = self.documents.values().collect()
  for pair in self.contents.renamed(documents) {
    let (at, path) = pair
    let document = documents[at]
    // It may be another document after all.
    if document.agreed is Some({ text, .. }) &&
      self.contents.texts.get(path) != Some(text) {
      ignore(self.folder.keep_copy(document.path, text))
    }
    self.remember({ ..document, path, })
  }
}

///|
async fn Pass::sync_text(self : Pass, document : Document) -> Unit {
  let path = document.path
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
  guard document.agreed is Some(agreed) else {
    fail("a change without an answer was not settled")
  }
  let cloud = self.look_up(document.id, agreed)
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
      self.ask_about(path, ReadOnlyToken)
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
) -> Agreed? {
  match self.listed.get(id) {
    Some(Gone) => None
    Some(Live(revision, _)) if revision == agreed.revision => Some(agreed)
    _ =>
      match self.cloud.open(id) {
        Present(revision, text, _, path~) => {
          if path != self.path_in_cloud(id) {
            self.outdated = true
          }
          self.listed[id] = Live(revision, path)
          Some({ revision, text, })
        }
        Deleted(_) => {
          self.listed[id] = Gone
          None
        }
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
    self.received(document, cloud)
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
    if self.contents.texts.get(recovery) == Some(text) &&
      self.folder.holds(recovery, Some(text)) {
      return recovery
    }
    if self.folder.create(recovery, text) {
      self.contents.texts[recovery] = text
      return recovery
    }
  }
}

///|
fn Document::linked(
  id : @protocol.DocumentId,
  path : String,
  agreed~ : Agreed?,
  agreed_path~ : @protocol.DocumentPath?,
) -> Document {
  {
    id,
    path,
    agreed,
    agreed_path,
    moving_to: None,
    sending: None,
    recoveries: [],
  }
}

///|
/// Link a cloud document to the file at its path, or write one. The file comes
/// first: if the run ends here, the next one links it.
async fn Pass::take_at(
  self : Pass,
  id : @protocol.DocumentId,
  path : @protocol.DocumentPath,
  cloud : Agreed,
) -> Unit {
  let link = place => {
    Document::linked(id, place, agreed=Some(cloud), agreed_path=Some(path))
  }
  match self.folder.place_of(path) {
    Free(place) | Taken(place) if self.contents.ignored.covers(place) => ()
    // The other document reports what keeps it here.
    Free(place) | Taken(place) if self.document_at(place) is Some(_) => ()
    Unreachable => self.ask_about(path.value(), NotAFile)
    Free(place) =>
      if self.folder.create(place, cloud.text) {
        self.received(link(place), cloud)
      } else {
        self.refused_place(place)
      }
    Taken(place) =>
      if !self.report_blocked(place) &&
        self.contents.state_of(place) is Text(text) {
        if text == cloud.text {
          self.remember(link(place))
        } else {
          ignore(self.keep_recovery(place, text))
          self.receive(link(place), Some(text), cloud)
        }
      }
  }
}

///|
/// Link a cloud document that no folder had yet to a file that already has its
/// text, or write one that is named after it.
async fn Pass::take(
  self : Pass,
  id : @protocol.DocumentId,
  cloud : Agreed,
) -> Unit {
  let link = place => {
    Document::linked(id, place, agreed=Some(cloud), agreed_path=None)
  }
  let same = self
    .unlinked_files()
    .iter()
    .find_first(file => file.1 == cloud.text)
  if same is Some((place, _)) {
    self.remember(link(place))
  } else {
    let base = base_name(heading(cloud.text))
    for number = 1; ; number = number + 1 {
      let path = @protocol.DocumentPath::parse(numbered(base, number))
      guard self.owner(path) is None &&
        self.folder.place_of(path) is Free(place) &&
        self.document_at(place) is None else {
        continue
      }
      if self.contents.ignored.covers(place) {
        return
      }
      if self.folder.create(place, cloud.text) {
        self.received(link(place), cloud)
        break
      }
    }
  }
  if !self.send_path(self.documents[id]) {
    self.ask_about(self.documents[id].path, PathTaken)
  }
}

///|
async fn Pass::received(
  self : Pass,
  document : Document,
  cloud : Agreed,
) -> Unit {
  self.contents.texts[document.path] = cloud.text
  self.remember({ ..document, agreed: Some(cloud), })
  self.report.received.push(document.path)
}

///|
async fn Pass::send_new(self : Pass, place : String, text : String) -> Unit {
  guard path_of_file(place) is Some(path) else {
    return self.ask_about(place, UnsupportedName)
  }
  let reason = if self.owner(path) is Some(_) {
    Some(PathTaken)
  } else if !self.can_send {
    Some(ReadOnlyToken)
  } else {
    unsendable(text)
  }
  if reason is Some(reason) {
    return self.ask_about(place, reason)
  }
  let id = @protocol.DocumentId::parse(new_id())
  self.send(
    Document::linked(id, place, agreed=None, agreed_path=Some(path)),
    Save(text, now()),
  )
  if self.documents.get(id) is Some({ agreed: Some({ revision, .. }), .. }) {
    self.listed[id] = Live(revision, Some(path))
  }
}

///|
/// Why the cloud would not take this text as it is.
fn unsendable(text : String) -> Obstacle? {
  if text.contains("\r") {
    Some(CarriageReturn)
  } else if @utf8.encode(text).length() > @protocol.MAX_TEXT_BYTES {
    Some(TooLarge)
  } else {
    None
  }
}
