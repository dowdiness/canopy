///|
fn Doc::from_stored(stored : StoredDoc) -> Doc {
  let { id, text, changed_at, deleting, replica, } = stored
  {
    id,
    text,
    changed_at,
    deleting,
    replica,
    stored: Some(stored),
    writing: None,
    newer: None,
    refused_text: None,
    typing: false,
    edit_seq: 0,
    write_failed: false,
    offline: false,
    requesting: false,
    must_read: false,
  }
}

///|
/// A new local-only document that this device has not stored yet.
fn Doc::unsaved(id : DocumentId, text : String, changed_at : ChangeTime) -> Doc {
  {
    ..Doc::from_stored(StoredDoc::on_device(id, text, changed_at)),
    stored: None,
  }
}

///|
fn Doc::record(self : Doc) -> StoredDoc {
  let { id, text, changed_at, deleting, replica, .. } = self
  { id, text, changed_at, deleting, replica, }
}

///|
pub fn Doc::account(self : Self) -> AccountId? {
  self.replica.map(replica => replica.account)
}

///|
pub fn Doc::baseline(self : Self) -> Baseline {
  self.replica.map_or(Missing, replica => replica.baseline)
}

///|
fn Doc::pending(self : Doc) -> PendingOp? {
  self.replica.bind(replica => replica.pending)
}

///|
fn Doc::with_pending(self : Doc, pending : PendingOp?) -> Doc {
  { ..self, replica: self.replica.map(replica => { ..replica, pending, }), }
}

///|
fn Doc::with_baseline(self : Doc, baseline : Baseline) -> Doc {
  { ..self, replica: self.replica.map(replica => { ..replica, baseline, }), }
}

///|
pub fn Doc::is_deleting(self : Self) -> Bool {
  self.deleting
}

///|
/// The deletion is stored on this device, so the document is not shown any more.
pub fn Doc::is_tombstone(self : Self) -> Bool {
  self.deleting && self.stored is Some({ deleting: true, .. })
}

///|
pub fn Doc::save_state(self : Self) -> SaveState {
  if self.write_failed {
    SaveFailed
  } else if self.writing is Some(_) {
    Saving
  } else if self.stored == Some(self.record()) {
    Saved
  } else {
    Dirty
  }
}

///|
pub fn Doc::sync_phase(self : Self) -> SyncPhase? {
  guard self.replica is Some({ baseline, pending, .. }) else { return None }
  let phase : SyncPhase = if self.newer is Some(remote) && !self.deleting {
    if baseline.text() == Some(self.text) {
      UpdateAvailable(remote)
    } else {
      Diverged(remote)
    }
  } else if self.offline {
    RetryWait
  } else if pending is Some(_) {
    Sending
  } else if self.is_unsent() {
    self.pause().map_or(Sending, reason => Paused(reason))
  } else {
    Ready
  }
  Some(phase)
}

///|
/// The cloud does not have what the person wants.
fn Doc::is_unsent(self : Doc) -> Bool {
  match self.replica {
    None => false
    Some({ baseline, .. }) =>
      if self.deleting {
        baseline is Present(_, _, _)
      } else {
        baseline.text() != Some(self.text)
      }
  }
}

///|
/// Why what the person wants cannot be sent, however often it is tried.
fn Doc::pause(self : Doc) -> PauseReason? {
  if self.baseline().next_base_revision() is None {
    Some(RevisionLimitReached)
  } else if !self.deleting && self.refused_text == Some(self.text) {
    Some(DocumentTooLarge)
  } else {
    None
  }
}

///|
/// The change to send next, once nothing else about the document is open.
fn Doc::next_change(self : Doc) -> (BaseRevision, PendingContent)? {
  guard self.pending() is None &&
    self.newer is None &&
    !self.must_read &&
    self.is_unsent() &&
    self.pause() is None &&
    self.baseline().next_base_revision() is Some(base) else {
    return None
  }
  Some(
    (
      base,
      if self.deleting {
        Delete
      } else {
        Save(self.text, self.changed_at)
      },
    ),
  )
}

///|
/// The cloud could not be asked what it has now.
pub fn Doc::needs_read(self : Self) -> Bool {
  self.must_read && self.pending() is None
}

///|
/// The person deleted it and the cloud does not have it either.
fn Doc::is_gone(self : Doc) -> Bool {
  self.deleting &&
  (match self.replica {
    None => true
    Some({ baseline, pending, .. }) =>
      pending is None &&
      (
        self.newer is Some(Deleted(_)) ||
        (baseline is Missing && !self.must_read)
      )
  })
}

///|
fn Doc::known_revision(self : Doc) -> SavedRevision? {
  match self.newer {
    Some(Present(revision, _, _, ..) | Deleted(revision)) => Some(revision)
    Some(Missing) | None => self.baseline().revision()
  }
}

///|
fn Doc::knows(self : Doc, revision : SavedRevision) -> Bool {
  self.known_revision() is Some(known) && known >= revision
}

///|
/// Try again what failed.
fn Doc::retried(self : Doc) -> Doc {
  { ..self, write_failed: false, offline: false, }
}

///|
/// Wait for nothing any more, not even for the person to stop typing.
fn Doc::resumed(self : Doc) -> Doc {
  { ..self.retried(), typing: false, }
}

///|
/// Start to store the document as it is.
fn Doc::writing(self : Doc, request : Int32) -> Doc {
  { ..self, writing: Some({ request, record: Some(self.record()), }), }
}

///|
/// Take over a write that ended. The flag tells that a deletion was given up.
fn Doc::written(self : Doc, record : StoredDoc, ok : Bool) -> (Doc, Bool) {
  let doc = { ..self, writing: None, }
  if ok {
    return ({ ..doc, stored: Some(record), }, false)
  }
  // Only a change that is stored may be sent.
  let stored_pending = doc.stored
    .bind(stored => stored.replica)
    .bind(replica => replica.pending)
  let doc = if doc.pending() == stored_pending {
    doc
  } else {
    doc.with_pending(None)
  }
  if record.deleting && doc.deleting && !doc.is_tombstone() {
    (doc.kept(), true)
  } else {
    // What the person wants since then has not been tried yet.
    let current = record.text == doc.text && record.deleting == doc.deleting
    ({ ..doc, write_failed: doc.write_failed || current, }, false)
  }
}

///|
/// The deletion could not be stored, so the document stays.
fn Doc::kept(self : Doc) -> Doc {
  let doc = { ..self, deleting: false, }
  { ..doc, write_failed: doc.stored != Some(doc.record()), }
}

///|
priv enum Reading {
  Same(Doc)
  /// Both sides changed the text. The document now has the text of the cloud, and
  /// the text of this device needs a document of its own.
  Conflict(Doc)
}

///|
/// Compare what was read from the cloud with what this device has.
fn Doc::read(self : Doc, remote : RemoteDocument) -> Reading {
  let doc = { ..self, must_read: false, }
  let agreed = self.baseline().text()
  match remote {
    Present(revision, _, _, ..) | Deleted(revision) if self.known_revision()
      is Some(known) &&
      revision < known => Same(doc)
    Missing => Same({ ..doc.with_baseline(Missing), newer: None, })
    Deleted(_) => Same({ ..doc, newer: Some(remote), })
    Present(revision, text, changed_at, ..) => {
      let taken = {
        ..doc.with_baseline(Present(revision, text, changed_at)),
        newer: None,
      }
      let adopted = { ..taken.resumed(), text, changed_at, deleting: false, }
      if text == doc.text || agreed == Some(text) {
        Same(taken)
      } else if agreed != Some(doc.text) {
        Conflict(adopted)
      } else if doc.deleting {
        // Somebody edited what was deleted here, so it comes back.
        Same(adopted)
      } else {
        Same({ ..doc, newer: Some(remote), })
      }
    }
  }
}
