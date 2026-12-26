///|
const LOCAL_KEY_PREFIX : String = "doc/"

///|
const REPLICA_KEY_PREFIX : String = "replica/"

///|
pub fn local_storage_key(id : DocumentId) -> String {
  LOCAL_KEY_PREFIX + id.value()
}

///|
pub fn replica_storage_key(account : AccountId, id : DocumentId) -> String {
  REPLICA_KEY_PREFIX +
  account.value().length().to_string() +
  "/" +
  account.value() +
  "/" +
  id.value()
}

///|
pub fn doc_storage_key(doc : Doc) -> String {
  match doc.replica {
    None => local_storage_key(doc.id)
    Some(rep) => replica_storage_key(rep.account, doc.id)
  }
}

///|
/// Previous storage key superseded when a local-only document is promoted
/// to an account-scoped replica, so storage drivers can delete it in the
/// same atomic write transaction.
pub fn superseded_storage_key(doc : Doc) -> String? {
  match doc.replica {
    Some(_) => Some(local_storage_key(doc.id))
    None => None
  }
}

///|
#derive(ToJson, FromJson)
priv struct StoredReplica {
  account : AccountId
  baseline : Baseline
  pending : PendingOp?
}

///|
#derive(ToJson, FromJson)
priv enum StoredDoc {
  Local(id~ : DocumentId, text~ : String, changed_at~ : ChangeTime)
  Synced(
    id~ : DocumentId,
    text~ : String,
    changed_at~ : ChangeTime,
    deleting~ : Bool,
    replica~ : StoredReplica,
  )
}

///|
/// A change that this device decided on and that has no answer yet. It is stored
/// with the document. Until the answer, neither side's text can be judged.
fn SyncPhase::unanswered(self : SyncPhase) -> PendingOp? {
  match self {
    Staging(op) | Sending(op) | RetryWait(Some(op)) => Some(op)
    Ready | RetryWait(None) | Paused(_) | UpdateAvailable(_) | Diverged(_) =>
      None
  }
}

///|
pub fn encode_doc(doc : Doc) -> String {
  let stored : StoredDoc = match doc.replica {
    None => Local(id=doc.id, text=doc.text, changed_at=doc.changed_at)
    Some(rep) =>
      Synced(
        id=doc.id,
        text=doc.text,
        changed_at=doc.changed_at,
        deleting=doc.is_deleting(),
        replica={
          account: rep.account,
          baseline: rep.baseline,
          pending: rep.phase.unanswered(),
        },
      )
  }
  @json.ToJson::to_json(stored).stringify()
}

///|
pub fn decode_storage_entry(key : String, raw : String) -> Doc? {
  try {
    let stored : StoredDoc = @json.from_json(@json.parse(raw))
    let doc : Doc = match stored {
      Local(id~, text~, changed_at~) =>
        {
          id,
          text,
          saved_text: Some(text),
          changed_at,
          replica: None,
          save: Saved,
          lifecycle: Live,
          edit_seq: 0,
        }
      Synced(id~, text~, changed_at~, deleting~, replica~) => {
        let phase : SyncPhase = match replica.pending {
          Some(op) => RetryWait(Some(op))
          None =>
            if !deleting &&
              replica.baseline.next_base_revision() is None &&
              replica.baseline.text() != Some(text) {
              Paused(RevisionLimitReached)
            } else {
              Ready
            }
        }
        let lifecycle : DocLifecycle = if deleting { Tombstone } else { Live }
        {
          id,
          text,
          saved_text: Some(text),
          changed_at,
          replica: Some({
            account: replica.account,
            baseline: replica.baseline,
            phase,
          }),
          save: Saved,
          lifecycle,
          edit_seq: 0,
        }
      }
    }
    if key == doc_storage_key(doc) {
      Some(doc)
    } else {
      None
    }
  } catch {
    _ => None
  }
}
