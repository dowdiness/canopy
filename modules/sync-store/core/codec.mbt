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
#derive(ToJson, FromJson)
priv struct StoredReplica {
  account : AccountId
  baseline : Baseline
  pending : PendingOp?
}

///|
#derive(ToJson, FromJson)
priv struct StoredDoc {
  id : DocumentId
  text : String
  changed_at : ChangeTime
  deleting : Bool
  replica : StoredReplica?
}

///|
fn durable_pending(phase : SyncPhase) -> PendingOp? {
  match phase {
    Staging(op) | Sending(op) | RetryWait(Some(op)) => Some(op)
    Ready
    | RetryWait(None)
    | PausedTooLarge
    | UpdateAvailable(_)
    | Diverged(_) => None
  }
}

///|
pub fn encode_doc(doc : Doc) -> String {
  let stored : StoredDoc = {
    id: doc.id,
    text: doc.text,
    changed_at: doc.changed_at,
    deleting: doc.is_deleting(),
    replica: doc.replica.map(rep => {
      account: rep.account,
      baseline: rep.baseline,
      pending: durable_pending(rep.phase),
    }),
  }
  @json.ToJson::to_json(stored).stringify()
}

///|
pub fn decode_storage_entry(key : String, raw : String) -> Doc? {
  try {
    let stored : StoredDoc = @json.from_json(@json.parse(raw))
    if stored.deleting && stored.replica is None {
      return None
    }
    let replica : Replica? = stored.replica.map(r => {
      let phase : SyncPhase = match r.pending {
        Some(op) => RetryWait(Some(op))
        None => Ready
      }
      { account: r.account, baseline: r.baseline, phase, }
    })
    let lifecycle : DocLifecycle = if stored.deleting {
      Tombstone
    } else {
      Live
    }
    let doc : Doc = {
      id: stored.id,
      text: stored.text,
      saved_text: Some(stored.text),
      changed_at: stored.changed_at,
      replica,
      save: Saved,
      lifecycle,
      edit_seq: 0,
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
