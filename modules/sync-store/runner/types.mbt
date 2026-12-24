///|
/// Per-document terminal state that requires user or caller attention after a
/// headless run reaches quiescence.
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
    | RemoteOpenFailed(id~) => id
  }
}

///|
/// Run-level terminal outcome of a one-shot run-to-quiescence invocation.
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
/// `attention` always reflects all visible documents in the resulting workspace
/// that are not in a clean synced state, sorted by `DocumentId`.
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
fn collect_attention(ws : @core.Workspace) -> Array[DocAttention] {
  let items : Array[DocAttention] = []
  for doc in ws.docs() {
    guard ws.is_visible(doc) else { continue }
    if doc.save is SaveFailed {
      items.push(SaveFailed(id=doc.id))
    }
    match doc.sync_phase() {
      Some(Diverged(remote)) => items.push(Diverged(id=doc.id, remote~))
      Some(UpdateAvailable(remote)) =>
        items.push(UpdateAvailable(id=doc.id, remote~))
      Some(Paused(reason)) => items.push(Paused(id=doc.id, reason~))
      Some(RetryWait(_)) => items.push(RetryWait(id=doc.id))
      Some(Ready | Staging(_) | Sending(_)) | None => ()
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
