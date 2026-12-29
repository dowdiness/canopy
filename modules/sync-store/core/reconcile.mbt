// Other tabs store the same documents. So what is stored is somebody else's
// like the cloud: a write names the record it replaces, and when something else
// is there, what the person did in this tab is done to that instead.

///|
/// What the person sees of a record. The rest of it is what the device keeps
/// about the cloud.
fn text_shown(record : Record?) -> String? {
  record.bind(record => if record.deleting { None } else { Some(record.text) })
}

///|
/// What a document is after a write that found `theirs`. The person made `mine`
/// of `untouched` in this tab, and does the same to `theirs`. There is always one
/// document: what was written, here or there, counts more than a deletion.
///
/// What is kept about the cloud is taken from `theirs`, unless only this tab gave
/// the document to an account. So what this tab took from the cloud is left out,
/// and compared again. An operation that only this tab decided on was never sent,
/// because nothing stored it.
fn reconcile(untouched : Record?, mine : Record?, theirs : Record?) -> Record? {
  guard mine is Some(mine) else { return theirs }
  let was = text_shown(untouched)
  let here = text_shown(Some(mine))
  guard theirs is Some(theirs) else {
    return if here is Some(_) && here != was {
      Some(mine.with_pending(None))
    } else {
      None
    }
  }
  let theirs = if theirs.replica is None {
    { ..theirs, replica: mine.with_pending(None).replica, }
  } else {
    theirs
  }
  let there = text_shown(Some(theirs))
  if here == was || here == there {
    return Some(theirs)
  }
  if mine.deleting {
    return Some({ ..theirs, deleting: there == was, })
  }
  // A deletion may not have been sent yet, and must not be now. Any other change
  // may have arrived, and only its answer tells.
  let pending = theirs
    .pending()
    .filter(operation => !(operation.change is Delete(_)))
  let base = untouched.map(untouched => untouched.text)
  Some({
    ..theirs.with_pending(pending),
    text: merge(base~, mine=mine.text, theirs=theirs.text),
    changed_at: mine.changed_at,
    deleting: false,
  })
}

///|
/// Go on from what is stored, as if this tab had just read it. What this tab
/// knows of the cloud stays if it is newer. A request that nothing needs any more
/// has no answer that counts.
fn Doc::following(self : Doc, theirs : Record?) -> Doc {
  let cloud : Cloud = match theirs {
    // Only the device had it, or nobody knows whether the cloud still has it.
    None => if self.baseline() is Missing { Read(Missing) } else { Unknown }
    Some(record) =>
      match record.baseline() {
        Missing if self.wanted is None && self.cloud is Unknown => Read(Missing)
        Missing => self.cloud
        Present(revision, text, changed_at) => {
          let is_newer = match self.cloud.revision() {
            Some(known) => known > revision
            // The cloud has something else than this baseline.
            None =>
              self.cloud is Unknown &&
              self.baseline().revision() == Some(revision)
          }
          if is_newer {
            self.cloud
          } else {
            Read(Present(revision, text, changed_at, path=None))
          }
        }
      }
  }
  let doc = { ..self, wanted: theirs, stored: theirs, cloud, writing: Idle, }
  let pending = theirs.bind(Record::pending)
  let is_needed = self.stored.bind(Record::pending) == pending &&
    theirs is Some(_) &&
    (pending is Some(_) || doc.is_behind())
  { ..doc, asking: if is_needed { self.asking } else { Idle }, }
}

///|
/// A write found something else than this tab had seen.
fn Workspace::found(
  self : Workspace,
  doc : Doc,
  theirs : Record?,
  ids~ : IdGen,
) -> Transition {
  let wanted = reconcile(doc.untouched, doc.wanted, theirs)
  let untouched = match theirs {
    // The text stays although nothing is stored, and so does what it was made of.
    None if wanted is Some(_) => doc.untouched
    _ => theirs
  }
  self
  .with_doc({ ..doc.following(theirs), wanted, untouched, })
  .advance(doc.id, ids~, before=doc)
}

///|
/// The document has another text now than the Editor shows, or was about to be
/// deleted and stays.
fn Doc::told_after(self : Doc, before : Doc) -> Array[Event] {
  match (text_shown(before.wanted), text_shown(self.wanted)) {
    (Some(old), Some(new)) if old != new => [Replaced(self.id)]
    (None, Some(_)) if before.is_deleting() && !before.is_tombstone() =>
      [NotRemoved(self.id)]
    _ => []
  }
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
