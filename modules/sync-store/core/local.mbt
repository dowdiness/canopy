///|
/// Whether `id` is already occupied in local docs (including tombstones) or the
/// remote catalog.
pub fn Workspace::contains_id(self : Self, id : DocumentId) -> Bool {
  self.docs.contains(id) || self.remote_catalog.contains(id)
}

///|
/// Create a new live local document with initial text and schedule an autosave.
/// Returns `None` if `id` is already present in local docs or the remote catalog.
pub fn Workspace::create_doc(
  self : Self,
  id : DocumentId,
  text : String,
  now : ChangeTime,
) -> Transition? {
  if self.contains_id(id) {
    return None
  }
  let doc = { ..Doc::unsaved(id, text, now), typing: true, edit_seq: 1, }
  Some(Transition::of(self.with_doc(doc), io=[ScheduleAutosave(id, 1)]))
}

///|
/// Create a new live local document and persist it to local storage immediately.
/// Returns `None` if `id` is already present in local docs or the remote catalog.
pub fn Workspace::import_doc(
  self : Self,
  id : DocumentId,
  text : String,
  now : ChangeTime,
  ids~ : IdGen,
) -> Transition? {
  if self.contains_id(id) {
    return None
  }
  Some(self.with_doc(Doc::unsaved(id, text, now)).advance(id, ids~))
}

///|
pub fn Workspace::edit(
  self : Self,
  id : DocumentId,
  text : String,
  now : ChangeTime,
) -> Transition {
  guard self.docs.get(id) is Some(doc) && !doc.deleting && doc.text != text else {
    return Transition::pure(self)
  }
  let edit_seq = doc.edit_seq + 1
  let next = {
    ..doc,
    text,
    // Going back to the stored text leaves nothing to store.
    changed_at: match doc.stored {
      Some(stored) if stored.text == text => stored.changed_at
      _ => now
    },
    typing: true,
    write_failed: false,
    edit_seq,
  }
  Transition::of(self.with_doc(next), io=[ScheduleAutosave(id, edit_seq)])
}

///|
fn Workspace::autosave_elapsed(
  self : Self,
  id : DocumentId,
  seq? : Int32,
  ids~ : IdGen,
) -> Transition {
  guard self.docs.get(id) is Some(doc) &&
    doc.typing &&
    seq.unwrap_or(doc.edit_seq) == doc.edit_seq else {
    return Transition::pure(self)
  }
  self.continue_with(doc, ids~)
}

///|
/// Store `doc` and continue with it at once. An unsaved recovery document and its
/// original are one write, so both continue.
fn Workspace::continue_with(
  self : Workspace,
  doc : Doc,
  ids~ : IdGen,
) -> Transition {
  let mut state = self.with_doc(doc.resumed())
  if state.unsaved_recovery(doc.id) is Some((recovery, original)) {
    state = state.with_doc(recovery.resumed()).with_doc(original.resumed())
  }
  state.advance(doc.id, ids~)
}

///|
pub fn Workspace::flush_all(self : Self, ids~ : IdGen) -> Transition {
  let mut state = self
  let io : Array[IoEffect] = []
  for id, _ in self.docs {
    guard state.docs.get(id) is Some(doc) && (doc.typing || doc.write_failed) else {
      continue
    }
    let transition = state.continue_with(doc, ids~)
    state = transition.workspace
    io.append(transition.io)
  }
  Transition::of(state, io~)
}

///|
pub fn Workspace::retry_save(
  self : Self,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  guard self.docs.get(id) is Some(doc) && doc.write_failed else {
    return Transition::pure(self)
  }
  self.continue_with(doc, ids~)
}

///|
pub fn Workspace::delete(
  self : Self,
  id : DocumentId,
  ids~ : IdGen,
) -> Transition {
  guard self.docs.get(id) is Some(doc) && !doc.deleting else {
    return Transition::pure(self)
  }
  let deleting = { ..doc, deleting: true, }
  let deleting = if doc.newer is Some(Present(_, _, _, ..)) {
    { ..deleting, newer: None, must_read: true, }
  } else {
    deleting
  }
  self.continue_with(deleting, ids~)
}

///|
fn Workspace::save_completed(
  self : Self,
  request : Int32,
  id : DocumentId,
  ok : Bool,
  ids~ : IdGen,
) -> Transition {
  if self.remote_open is Committing(record, opening) && opening == request {
    return self.opening_stored(record, ok, ids~)
  }
  let (state, events) = self.end_write(request, id, ok)
  { ..state.share_failure(id, (a, b) => a || b).advance(id, ids~), events, }
}

///|
fn Workspace::fork_committed(
  self : Self,
  request : Int32,
  original_id : DocumentId,
  recovery_id : DocumentId,
  ok : Bool,
  ids~ : IdGen,
) -> Transition {
  guard self.unsaved_recovery(original_id) is Some((_, original)) &&
    original.writing is Some({ request: active, .. }) &&
    active == request else {
    return Transition::pure(self)
  }
  let (state, recovery_events) = self.end_write(request, recovery_id, ok)
  let (state, events) = state.end_write(request, original_id, ok)
  events.append(recovery_events)
  let state = if ok {
    state.without_recovery(original_id)
  } else {
    // What changed since then has not been tried yet.
    state.share_failure(original_id, (a, b) => a && b)
  }
  let first = state.advance(recovery_id, ids~)
  let second = first.workspace.advance(original_id, ids~)
  { workspace: second.workspace, io: [..first.io, ..second.io], events, }
}

///|
fn Workspace::end_write(
  self : Workspace,
  request : Int32,
  id : DocumentId,
  ok : Bool,
) -> (Workspace, Array[Event]) {
  guard self.docs.get(id) is Some(doc) &&
    doc.writing is Some({ request: active, record: Some(record), }) &&
    active == request else {
    return (self, [])
  }
  let (next, kept) = doc.written(record, ok)
  (self.with_doc(next), if kept { [DeleteSaveFailed(id)] } else { [] })
}

///|
fn Workspace::delete_completed(
  self : Self,
  request : Int32,
  id : DocumentId,
  ok : Bool,
  ids~ : IdGen,
) -> Transition {
  guard self.docs.get(id) is Some(doc) &&
    doc.writing is Some({ request: active, record: None, }) &&
    active == request else {
    return Transition::pure(self)
  }
  let events : Array[Event] = [DeleteCompleted(id, ok)]
  if ok {
    let original = self.unsaved_recovery(id).map(pair => pair.1.id)
    let state = self.without_doc(id)
    return match original {
      Some(original) => { ..state.advance(original, ids~), events, }
      None => Transition::of(state, events~)
    }
  }
  let doc = { ..doc, writing: None, }
  let next = if doc.is_tombstone() {
    { ..doc, write_failed: true, }
  } else {
    doc.kept()
  }
  let state = self.with_doc(next).share_failure(id, (a, b) => a || b)
  { ..state.advance(id, ids~), events, }
}

///|
/// An unsaved recovery document and its original are one write, so either both
/// failed or none.
fn Workspace::share_failure(
  self : Workspace,
  id : DocumentId,
  combine : (Bool, Bool) -> Bool,
) -> Workspace {
  guard self.unsaved_recovery(id) is Some((recovery, original)) else {
    return self
  }
  let write_failed = combine(recovery.write_failed, original.write_failed)
  self
  .with_doc({ ..recovery, write_failed, })
  .with_doc({ ..original, write_failed, })
}
