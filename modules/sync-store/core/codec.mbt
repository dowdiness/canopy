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
pub fn doc_storage_key(doc : StoredDoc) -> String {
  match doc.replica {
    None => local_storage_key(doc.id)
    Some(rep) => replica_storage_key(rep.account, doc.id)
  }
}

///|
/// Previous storage key superseded when a local-only document is promoted
/// to an account-scoped replica, so storage drivers can delete it in the
/// same atomic write transaction.
pub fn superseded_storage_key(doc : StoredDoc) -> String? {
  match doc.replica {
    Some(_) => Some(local_storage_key(doc.id))
    None => None
  }
}

///|
/// The JSON of `StoredDoc`. It cannot change, or documents that are already
/// stored no longer decode.
#derive(ToJson, FromJson)
priv enum StoredJson {
  Local(id~ : DocumentId, text~ : String, changed_at~ : ChangeTime)
  Synced(
    id~ : DocumentId,
    text~ : String,
    changed_at~ : ChangeTime,
    deleting~ : Bool,
    replica~ : Replica,
  )
}

///|
pub fn encode_doc(doc : StoredDoc) -> String {
  let { id, text, changed_at, deleting, replica, } = doc
  let stored : StoredJson = match replica {
    None => Local(id~, text~, changed_at~)
    Some(replica) => Synced(id~, text~, changed_at~, deleting~, replica~)
  }
  @json.ToJson::to_json(stored).stringify()
}

///|
pub fn decode_storage_entry(key : String, raw : String) -> StoredDoc? {
  let stored : StoredJson = @json.from_json(@json.parse(raw)) catch {
    _ => return None
  }
  let doc : StoredDoc = match stored {
    Local(id~, text~, changed_at~) => StoredDoc::on_device(id, text, changed_at)
    Synced(id~, text~, changed_at~, deleting~, replica~) =>
      { id, text, changed_at, deleting, replica: Some(replica), }
  }
  if key == doc_storage_key(doc) {
    Some(doc)
  } else {
    None
  }
}
