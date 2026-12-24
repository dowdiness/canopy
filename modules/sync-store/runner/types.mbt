///|
/// Per-document terminal state that requires user or caller attention after a
/// headless run reaches quiescence.
///
/// Note on `DeleteFailed`: this covers both a cancelled deletion where the
/// document reverted to `Live` (e.g. local `delete_doc` or tombstone save
/// failed) and a post-ack local cleanup failure where the remote delete
/// succeeded and the document remains a `Tombstone`. Callers choosing user
/// guidance should inspect `doc.lifecycle` in `Runner::workspace()`.
#derive(Eq, Debug)
pub enum DocAttention {
  Diverged(id~ : @protocol.DocumentId, remote~ : @protocol.RemoteDocument)
  UpdateAvailable(
    id~ : @protocol.DocumentId,
    remote~ : @protocol.RemoteDocument,
  )
  Paused(id~ : @protocol.DocumentId, reason~ : @core.PauseReason)
  RetryWait(id~ : @protocol.DocumentId)
  SaveFailed(id~ : @protocol.DocumentId)
  DeleteFailed(id~ : @protocol.DocumentId)
  FetchFailed(
    id~ : @protocol.DocumentId,
    remote_revision~ : @protocol.SavedRevision,
  )
  RemoteOpenFailed(id~ : @protocol.DocumentId)
}

///|
pub fn DocAttention::document_id(self : DocAttention) -> @protocol.DocumentId {
  match self {
    Diverged(id~, ..)
    | UpdateAvailable(id~, ..)
    | Paused(id~, ..)
    | RetryWait(id~)
    | SaveFailed(id~)
    | DeleteFailed(id~)
    | FetchFailed(id~, ..)
    | RemoteOpenFailed(id~) => id
  }
}

///|
/// Run-level terminal outcome of a one-shot run-to-quiescence invocation.
/// `AccountChanged` carries the account that was active before the transport
/// reported the account mismatch.
#derive(Eq, Debug)
pub enum Outcome {
  Synced
  NeedsAttention
  AccountChanged(@protocol.AccountId)
  SignedOut
  SessionUnavailable
  CatalogUnavailable
  SignOutFailed
  StepLimitExceeded
}

///|
/// Summary of a completed one-shot run.
/// `attention` reflects all documents in the resulting workspace that failed
/// local persistence, all visible documents not in a clean synced state, and
/// any `DeleteFailed` events emitted during this run (deletion failures are
/// reported only on the run in which they occur), sorted by `DocumentId`.
#derive(Eq, Debug)
pub struct RunReport {
  outcome : Outcome
  attention : Array[DocAttention]
  events : Array[@core.Event]
  steps : Int32
}

///|
priv enum HaltReason {
  AccountChanged(@protocol.AccountId)
  StepLimitExceeded
}

///|
fn collect_attention(
  ws : @core.Workspace,
  events : Array[@core.Event],
) -> Array[DocAttention] {
  let items : Array[DocAttention] = []
  let delete_failed : Map[@protocol.DocumentId, Bool] = Map([])
  for event in events {
    match event {
      DeleteCompleted(id, false) | DeleteSaveFailed(id) =>
        delete_failed[id] = true
      _ => ()
    }
  }
  for id, _ in delete_failed {
    items.push(DeleteFailed(id~))
  }
  for doc in ws.docs() {
    if doc.save is SaveFailed {
      items.push(SaveFailed(id=doc.id))
    }
    guard ws.is_visible(doc) else { continue }
    match doc.sync_phase() {
      Some(Diverged(remote)) => items.push(Diverged(id=doc.id, remote~))
      Some(UpdateAvailable(remote)) =>
        items.push(UpdateAvailable(id=doc.id, remote~))
      Some(Paused(reason)) => items.push(Paused(id=doc.id, reason~))
      Some(RetryWait(_)) => items.push(RetryWait(id=doc.id))
      Some(Ready) =>
        if doc.lifecycle is Live && ws.remote_entry(doc.id) is Some(entry) {
          let local_rev = doc.baseline().revision().map_or(0.0, r => r.value())
          if entry.revision().value() > local_rev {
            items.push(FetchFailed(id=doc.id, remote_revision=entry.revision()))
          }
        }
      Some(Staging(_) | Sending(_)) | None => ()
    }
  }
  if ws.remote_open() is Failed(id) {
    items.push(RemoteOpenFailed(id~))
  }
  items.sort_by((a, b) => Compare::compare(a.document_id(), b.document_id()))
  items
}

///|
fn classify_outcome(
  ws : @core.Workspace,
  halted : HaltReason?,
  attention : Array[DocAttention],
) -> Outcome {
  match halted {
    Some(AccountChanged(account)) => return AccountChanged(account)
    Some(StepLimitExceeded) => return StepLimitExceeded
    None => ()
  }
  match ws.session() {
    SignedOut => return SignedOut
    SessionUnavailable => return SessionUnavailable
    SignOutFailed(_, _) => return SignOutFailed
    Checking | SigningOut(_, _) | SignedIn(_, _) => ()
  }
  if ws.catalog_status() is Unavailable {
    return CatalogUnavailable
  }
  if !attention.is_empty() {
    NeedsAttention
  } else {
    Synced
  }
}
