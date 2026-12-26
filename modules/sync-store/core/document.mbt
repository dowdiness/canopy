///|
fn Record::on_device(
  id : DocumentId,
  text : String,
  changed_at : ChangeTime,
) -> Record {
  { id, text, changed_at, deleting: false, replica: None, }
}

///|
fn Record::baseline(self : Record) -> Baseline {
  self.replica.map_or(Missing, replica => replica.baseline)
}

///|
fn Record::pending(self : Record) -> Operation? {
  self.replica.bind(replica => replica.pending)
}

///|
fn Record::with_pending(self : Record, pending : Operation?) -> Record {
  { ..self, replica: self.replica.map(replica => { ..replica, pending, }), }
}

///|
fn Record::with_baseline(self : Record, baseline : Baseline) -> Record {
  { ..self, replica: self.replica.map(replica => { ..replica, baseline, }), }
}

///|
/// The cloud does not have what the person wants.
fn Record::is_unsent(self : Record) -> Bool {
  if self.deleting {
    self.baseline() is Present(_, _, _)
  } else {
    self.has_unsent_text()
  }
}

///|
fn Record::has_unsent_text(self : Record) -> Bool {
  self.baseline().text() != Some(self.text)
}

///|
/// Take over the version of the cloud. No text of the person may be left here.
fn Record::with_cloud(
  self : Record,
  revision : SavedRevision,
  text : String,
  changed_at : ChangeTime,
) -> Record {
  {
    ..self.with_baseline(Present(revision, text, changed_at)),
    text,
    changed_at,
    deleting: false,
  }
}

///|
/// A document of which nothing is known.
fn Doc::unknown(id : DocumentId) -> Doc {
  {
    id,
    wanted: None,
    stored: None,
    cloud: Unknown,
    writing: Idle,
    asking: Idle,
    refused_text: None,
    typing: None,
    waits_for: None,
  }
}

///|
fn Doc::from_stored(record : Record) -> Doc {
  {
    ..Doc::unknown(record.id),
    wanted: Some(record),
    stored: Some(record),
    cloud: match record.baseline() {
      Missing => Read(Missing)
      Present(revision, text, changed_at) =>
        Read(Present(revision, text, changed_at, path=None))
    },
  }
}

///|
/// A new document that is not stored yet.
fn Doc::unsaved(id : DocumentId, text : String, changed_at : ChangeTime) -> Doc {
  { ..Doc::from_stored(Record::on_device(id, text, changed_at)), stored: None, }
}

///|
/// What the person has, or else the beginning of what the cloud has.
fn Doc::content(self : Doc) -> (String, ChangeTime)? {
  match (self.wanted, self.cloud) {
    (Some(record), _) => Some((record.text, record.changed_at))
    (None, Listed(_, text, changed_at) | Read(Present(_, text, changed_at, ..))) =>
      Some((text, changed_at))
    (None, Unknown | Read(Missing | Deleted(_))) => None
  }
}

///|
/// The text on the screen.
pub fn Doc::text(self : Self) -> String {
  self.content().map_or("", content => content.0)
}

///|
pub fn Doc::account(self : Self) -> AccountId? {
  self.wanted.bind(record => record.replica).map(replica => replica.account)
}

///|
fn Doc::baseline(self : Doc) -> Baseline {
  self.wanted.map_or(Missing, Record::baseline)
}

///|
pub fn Doc::is_deleting(self : Self) -> Bool {
  self.wanted is Some({ deleting: true, .. })
}

///|
/// The deletion is stored on this device, so the document is not shown any more.
fn Doc::is_tombstone(self : Doc) -> Bool {
  self.is_deleting() && self.stored is Some({ deleting: true, .. })
}

///|
fn Cloud::revision(self : Cloud) -> SavedRevision? {
  match self {
    Unknown | Read(Missing) => None
    Listed(revision, _, _)
    | Read(Present(revision, _, _, ..) | Deleted(revision)) => Some(revision)
  }
}

///|
/// Only what the list says, so that the text is read again.
fn Cloud::unread(self : Cloud) -> Cloud {
  match self {
    Read(Present(revision, text, changed_at, ..)) =>
      Listed(revision, text, changed_at)
    cloud => cloud
  }
}

///|
/// The cloud has something else than the baseline.
fn Doc::is_behind(self : Doc) -> Bool {
  match (self.cloud, self.baseline().revision()) {
    (Unknown, _) => true
    (Read(Missing), known) => known is Some(_)
    (_, None) => true
    (cloud, Some(known)) =>
      cloud.revision() is Some(revision) && revision > known
  }
}

///|
/// The latest revision that is known to exist.
fn Doc::known_revision(self : Doc) -> SavedRevision? {
  match (self.cloud.revision(), self.baseline().revision()) {
    (Some(cloud), Some(known)) =>
      Some(if cloud > known { cloud } else { known })
    (cloud, None) => cloud
    (None, known) => known
  }
}

///|
/// The list told something newer, or a refused change that there is something else
/// than the baseline.
fn Doc::is_contradicted_by(self : Doc, remote : RemoteDocument) -> Bool {
  match Cloud::Read(remote).revision() {
    Some(revision) if self.known_revision() is Some(known) && revision < known =>
      true
    revision =>
      self.wanted is Some(_) &&
      self.cloud is Unknown &&
      revision == self.baseline().revision()
  }
}

///|
/// The person deleted it, and the cloud does not have it either.
fn Doc::is_gone(self : Doc) -> Bool {
  self.wanted is Some(record) &&
  record.deleting &&
  record.pending() is None &&
  (record.replica is None || self.cloud is Read(Missing | Deleted(_)))
}

///|
/// What has to be on this device.
fn Doc::to_store(self : Doc) -> Record? {
  if self.is_gone() {
    None
  } else {
    self.wanted
  }
}

///|
/// Why what the person wants cannot be sent, however often it is tried.
fn Doc::pause(self : Doc) -> PauseReason? {
  if self.baseline().next_base_revision() is None {
    Some(RevisionLimitReached)
  } else if self.wanted is Some({ deleting: false, text, .. }) &&
    self.refused_text == Some(text) {
    Some(DocumentTooLarge)
  } else {
    None
  }
}

///|
/// The change that gives the cloud what the person wants, if it can be sent.
fn Doc::next_change(self : Doc) -> Change? {
  guard self.wanted is Some(record) &&
    record.is_unsent() &&
    !self.is_behind() &&
    self.pause() is None &&
    self.baseline().next_base_revision() is Some(base) else {
    return None
  }
  Some(
    if record.deleting {
      Delete(base)
    } else if self.baseline() is Missing {
      Create(record.text, record.changed_at, path=None)
    } else {
      Save(base, record.text, record.changed_at)
    },
  )
}

///|
/// The text is stored, but not the change that has to be sent.
fn Doc::could_not_decide(self : Doc) -> Bool {
  self.writing is Failed(_) &&
  self.stored == self.wanted &&
  self.next_change() is Some(_)
}

///|
pub fn Doc::sync_phase(self : Self) -> SyncPhase? {
  guard self.wanted is Some({ replica: Some({ pending, .. }), .. } as record) else {
    return None
  }
  let settled = pending is None && !record.deleting && self.is_behind()
  let phase : SyncPhase = if settled && self.cloud is Read(Deleted(_)) {
    DeletedInCloud(edited=record.has_unsent_text())
  } else if settled &&
    self.cloud is Read(Present(_, _, _, ..)) &&
    !record.has_unsent_text() {
    UpdateAvailable
  } else if self.asking is Failed(_) || self.could_not_decide() {
    RetryWait
  } else if pending is Some(_) || self.is_behind() {
    Sending
  } else if record.is_unsent() {
    self.pause().map_or(Sending, reason => Paused(reason))
  } else {
    Ready
  }
  Some(phase)
}

///|
/// Learn from the list that the cloud has something newer.
fn Doc::learn(self : Doc, cloud : Cloud) -> Doc {
  if self.known_revision() is Some(known) &&
    cloud.revision() is Some(revision) &&
    revision <= known {
    return self
  }
  // The answer to a read that is under way may be older.
  let reading = self.asking is Running(_) &&
    self.wanted.bind(Record::pending) is None
  { ..self, cloud, asking: if reading { Idle } else { self.asking }, }
}

///|
/// Try again what failed.
fn Doc::retried(self : Doc) -> Doc {
  {
    ..self,
    writing: if self.writing is Failed(_) {
      Idle
    } else {
      self.writing
    },
    asking: if self.asking is Failed(_) {
      Idle
    } else {
      self.asking
    },
  }
}

///|
/// Forget what was read to open the document, and any answer that is still on its
/// way.
fn Doc::unread(self : Doc) -> Doc {
  { ..self.retried(), wanted: None, asking: Idle, cloud: self.cloud.unread(), }
}

///|
priv enum Comparison {
  Same(Record)
  /// Both sides changed the text. The record now has the text of the cloud, and
  /// the text of the person needs a document of its own.
  Conflict(Record)
}

///|
/// Compare what the person has with a newer version of the cloud.
fn Record::compare_with(self : Record, cloud : RemoteDocument) -> Comparison {
  match cloud {
    Missing => Same(self.with_baseline(Missing))
    // The person decides about it.
    Deleted(_) => Same(self)
    Present(revision, text, changed_at, ..) =>
      if text == self.text || self.baseline().text() == Some(text) {
        Same(self.with_baseline(Present(revision, text, changed_at)))
      } else if self.has_unsent_text() {
        Conflict(self.with_cloud(revision, text, changed_at))
      } else if self.deleting {
        // Somebody edited what was deleted here, so it comes back.
        Same(self.with_cloud(revision, text, changed_at))
      } else {
        // The person decides when to take it.
        Same(self)
      }
  }
}
