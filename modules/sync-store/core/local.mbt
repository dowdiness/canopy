///|
fn Workspace::load(
  self : Workspace,
  records : Array[Record],
  ids~ : IdGen,
) -> Transition {
  let state = records
    .iter()
    .fold(init=self, (state, record) => state.with_doc(Doc::from_stored(record)))
  state.advance_all(ids~)
}

///|
/// Create a new document of this device, under an ID that was never used, and
/// schedule an autosave.
pub fn Workspace::create_doc(
  self : Self,
  id : DocumentId,
  text : String,
  now : ChangeTime,
) -> Transition {
  self.type_into(Doc::unsaved(id, text, now))
}

///|
/// Create a new document of this device, under an ID that was never used, and
/// store it at once.
pub fn Workspace::import_doc(
  self : Self,
  id : DocumentId,
  text : String,
  now : ChangeTime,
  ids~ : IdGen,
) -> Transition {
  self.with_doc(Doc::unsaved(id, text, now)).advance(id, ids~)
}

///|
pub fn Workspace::edit(
  self : Self,
  id : DocumentId,
  text : String,
  now : ChangeTime,
) -> Transition {
  guard self.find(id) is Some(doc) &&
    doc.wanted is Some(record) &&
    !record.deleting &&
    record.text != text else {
    return Transition::pure(self)
  }
  // Going back to the stored text leaves nothing to store.
  let changed_at = match doc.stored {
    Some(stored) if stored.text == text => stored.changed_at
    _ => now
  }
  let wanted = Some({ ..record, text, changed_at, })
  self.type_into({ ..doc, wanted, })
}

///|
/// Take over what was typed. The rest follows once the person pauses.
fn Workspace::type_into(self : Workspace, doc : Doc) -> Transition {
  let timer = self.next_number
  let state = self.with_doc({ ..doc, typing: Some(timer), })
  Transition::of({ ..state, next_number: timer + 1, }, io=[
    ScheduleAutosave(doc.id, timer),
  ])
}

///|
fn Workspace::autosave_elapsed(
  self : Workspace,
  id : DocumentId,
  timer : Int32,
  ids~ : IdGen,
) -> Transition {
  if self.doc(id).typing == Some(timer) {
    self.retry(id, ids~)
  } else {
    Transition::pure(self)
  }
}

///|
/// Continue with a document now, and try again what failed about it.
pub fn Workspace::retry(
  self : Self,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  self.with_doc({ ..self.doc(id).retried(), typing: None, }).advance(id, ids~)
}

///|
/// Store everything that is not stored yet.
pub fn Workspace::flush_all(self : Self, ids~ : IdGen) -> Transition {
  let unsaved = self
    .docs()
    .filter(doc => !(doc.save_state() is Saved))
    .map(doc => doc.id)
    .collect()
  unsaved
  .iter()
  .fold(init=Transition::pure(self), (transition, id) => {
    transition.and_then(state => state.retry(id, ids~))
  })
}

///|
pub fn Workspace::delete(
  self : Self,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  guard self.find(id) is Some(doc) &&
    doc.wanted is Some(record) &&
    !record.deleting else {
    return Transition::pure(self)
  }
  self.want_deleted(doc, record, ids~)
}

///|
fn Workspace::want_deleted(
  self : Workspace,
  doc : Doc,
  record : Record,
  ids~ : IdGen,
) -> Transition {
  let wanted = Some({ ..record, deleting: true, })
  self.with_doc({ ..doc, wanted, }).retry(doc.id, ids~).telling_deletions(self)
}

///|
/// Tell which documents a deletion took from the list. An account that is left
/// takes its documents along without deleting them.
fn Transition::telling_deletions(
  self : Transition,
  before : Workspace,
) -> Transition {
  let deleted = before
    .docs()
    .filter(doc => {
      before.shows(doc) &&
      self.workspace.find(doc.id).map_or(true, Doc::is_tombstone)
    })
    .map(doc => Event::Deleted(doc.id))
  { ..self, events: [..self.events, ..deleted], }
}

///|
fn Workspace::written(
  self : Workspace,
  id : DocumentId,
  result : WriteResult,
  ids~ : IdGen,
) -> Transition {
  let doc = self.doc(id)
  guard doc.writing is Running(record) else { return Transition::pure(self) }
  match result {
    Done => {
      let untouched = match record {
        // A version of the cloud that the person accepted meanwhile is newer.
        Some(record) if record.pending() is Some(_) ||
          record.baseline() == doc.baseline() => Some(record)
        _ => doc.untouched
      }
      let written = { ..doc, stored: record, untouched, writing: Idle, }
      let is_removed = record is None && written.is_gone()
      let state = self.with_doc(
        if is_removed {
          { ..written, wanted: None, }
        } else {
          written
        },
      )
      state.advance(id, ids~)
    }
    Found(theirs) => self.found(doc, theirs, ids~)
    Failed => {
      let (failed, events) = doc.with_failed_write(record)
      Transition::of(self.with_doc(failed), events~).and_then(state => {
        state.advance(id, ids~)
      })
    }
  }
}

///|
/// What was decided together with this write was not decided, as nothing stores
/// it: an operation, and a deletion.
fn Doc::with_failed_write(self : Doc, record : Record?) -> (Doc, Array[Event]) {
  guard self.wanted is Some(wanted) else {
    return ({ ..self, writing: Failed(record), }, [])
  }
  let pending = if wanted.pending() == self.stored.bind(Record::pending) {
    wanted.pending()
  } else {
    None
  }
  let wanted = wanted.with_pending(pending)
  let is_kept = record.map_or(true, record => record.deleting) &&
    wanted.deleting &&
    !self.is_tombstone()
  (
    {
      ..self,
      wanted: Some(
        if is_kept {
          { ..wanted, deleting: false, }
        } else {
          wanted
        },
      ),
      writing: Failed(record.map(record => record.with_pending(pending))),
    },
    if is_kept {
      [NotRemoved(self.id)]
    } else {
      []
    },
  )
}
