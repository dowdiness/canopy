// Other tabs store the same documents. So what is stored is somebody else's
// like the cloud: a write names the record it replaces, and when something else
// is there, three records are compared: the one that was there before, the one
// of this tab, and the one that is there now.

///|
/// What the person sees of a record. The rest of it is what the device keeps
/// about the cloud.
fn text_shown(record : Record?) -> String? {
  record.bind(record => if record.deleting { None } else { Some(record.text) })
}

///|
/// What a document is after a write that found `theirs` where it had seen `base`.
/// `mine` is what the person has in this tab. There is always one: what was
/// written, here or there, counts more than a deletion.
///
/// What is kept about the cloud is always taken from `theirs`. An operation that
/// only this tab decided on was never sent, because nothing stored it.
fn reconcile(base : Record?, mine : Record?, theirs : Record?) -> Record? {
  let was = text_shown(base)
  let here = text_shown(mine)
  let there = text_shown(theirs)
  guard here != was && here != there && mine is Some(mine) else {
    return theirs
  }
  match (here, theirs) {
    (None, Some(theirs)) if there == was => Some({ ..theirs, deleting: true, })
    (None, _) => theirs
    (Some(_), None) => Some(mine.with_pending(None))
    (Some(text), Some(theirs)) =>
      Some({
        ..theirs,
        text: match there {
          Some(theirs) => merge(base=was, mine=text, theirs~)
          None => text
        },
        changed_at: mine.changed_at,
        deleting: false,
      })
  }
}

///|
/// Go on from what is stored, as if this tab had just read it. What is known
/// of the cloud stays. A request for another operation than the stored one
/// has no answer that counts any more.
fn Doc::following(self : Doc, theirs : Record?) -> Doc {
  let same_operation = self.stored.bind(Record::pending) ==
    theirs.bind(Record::pending)
  let doc = {
    ..self,
    wanted: theirs,
    stored: theirs,
    writing: Idle,
    asking: if same_operation {
      self.asking
    } else {
      Idle
    },
  }
  match theirs {
    None => { ..doc, cloud: Unknown, asking: Idle, }
    Some(record) =>
      match record.baseline() {
        Present(revision, text, changed_at) =>
          doc.learn(Read(Present(revision, text, changed_at, path=None)))
        Missing if self.wanted is None && self.cloud is Unknown =>
          { ..doc, cloud: Read(Missing), }
        Missing => doc
      }
  }
}

///|
/// A write found something else than this tab had seen.
fn Workspace::found(
  self : Workspace,
  doc : Doc,
  theirs : Record?,
  ids~ : IdGen,
) -> Transition {
  let wanted = reconcile(doc.stored, doc.wanted, theirs)
  self
  .replace_text(doc, { ..doc.following(theirs), wanted, })
  .and_then(state => state.advance(doc.id, ids~))
}

///|
/// Tell when the document has another text now than the Editor shows, or was
/// about to be deleted and stays.
fn Workspace::replace_text(
  self : Workspace,
  before : Doc,
  after : Doc,
) -> Transition {
  let events : Array[Event] = match
    (text_shown(before.wanted), text_shown(after.wanted)) {
    (Some(old), Some(new)) if old != new => [Replaced(after.id)]
    (None, Some(_)) if before.is_deleting() && !before.is_tombstone() =>
      [NotRemoved(after.id)]
    _ => []
  }
  Transition::of(self.with_doc(after), events~)
}

///|
/// Look whether the device still has what this tab has seen of these documents.
fn Workspace::changed_elsewhere(
  self : Workspace,
  documents : Array[DocumentId],
  ids~ : IdGen,
) -> Transition {
  documents
  .iter()
  .fold(init=self, (state, id) => {
    state.with_doc({ ..state.doc(id), stale: true, })
  })
  .advance_each(documents, ids~)
}

///|
/// The documents of which these records, which are all that is stored, tell
/// something else than this tab has seen. They may be older than its last write.
fn Workspace::differing_from(
  self : Workspace,
  records : Array[Record],
) -> Array[DocumentId] {
  let changed = records
    .iter()
    .filter(record => self.doc(record.id).stored != Some(record))
    .map(record => record.id)
    .collect()
  let stored = @set.Set(records.map(record => record.id))
  for doc in self.docs.values() {
    if doc.stored is Some(_) && !stored.contains(doc.id) {
      changed.push(doc.id)
    }
  }
  changed
}

///|
/// Read again what is stored, as when the person comes back to this tab.
pub fn Workspace::reread(self : Self) -> Transition {
  Transition::of(self, io=[Reread])
}
