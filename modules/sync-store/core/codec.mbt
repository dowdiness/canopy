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
fn encode_baseline(baseline : Baseline) -> Json {
  match baseline {
    Missing => Json::null()
    Present(rev, text, changed_at) => {
      let obj : Map[String, Json] = Map([], capacity=3)
      obj["revision"] = Json::number(rev.value())
      obj["text"] = Json::string(text)
      obj["changed_at"] = Json::number(changed_at.value())
      Json::object(obj)
    }
  }
}

///|
fn decode_baseline(json : Json) -> Baseline? {
  try {
    match json {
      Null => Some(Missing)
      Object(obj) =>
        match (obj.get("revision"), obj.get("text"), obj.get("changed_at")) {
          (Some(Number(rev, ..)), Some(String(text)), Some(Number(at, ..))) =>
            Some(
              Present(SavedRevision::parse(rev), text, ChangeTime::parse(at)),
            )
          _ => None
        }
      _ => None
    }
  } catch {
    _ => None
  }
}

///|
fn encode_pending(op : PendingOp?) -> Json {
  match op {
    None => Json::null()
    Some(op) => {
      let obj : Map[String, Json] = Map([], capacity=5)
      obj["id"] = Json::string(op.id.value())
      obj["base_revision"] = Json::number(op.base_revision)
      match op.content {
        Save(text, changed_at) => {
          obj["kind"] = Json::string("save")
          obj["text"] = Json::string(text)
          obj["changed_at"] = Json::number(changed_at.value())
        }
        Delete => obj["kind"] = Json::string("delete")
      }
      Json::object(obj)
    }
  }
}

///|
fn decode_pending(json : Json) -> PendingOp?? {
  try {
    match json {
      Null => Some(None)
      Object(obj) =>
        match (obj.get("id"), obj.get("base_revision"), obj.get("kind")) {
          (
            Some(String(raw_id)),
            Some(Number(base_revision, ..)),
            Some(String(kind)),
          ) if @protocol.valid_base_revision(base_revision) => {
            let id = OperationId::parse(raw_id)
            match kind {
              "save" =>
                match (obj.get("text"), obj.get("changed_at")) {
                  (Some(String(text)), Some(Number(at, ..))) =>
                    Some(
                      Some({
                        id,
                        base_revision,
                        content: Save(text, ChangeTime::parse(at)),
                      }),
                    )
                  _ => None
                }
              "delete" => Some(Some({ id, base_revision, content: Delete, }))
              _ => None
            }
          }
          _ => None
        }
      _ => None
    }
  } catch {
    _ => None
  }
}

///|
pub fn encode_doc(doc : Doc) -> String {
  let obj : Map[String, Json] = Map([], capacity=5)
  obj["id"] = Json::string(doc.id.value())
  obj["text"] = Json::string(doc.text)
  obj["changed_at"] = Json::number(doc.changed_at.value())
  match doc.replica {
    None => ()
    Some(rep) => {
      obj["deleting"] = Json::boolean(doc.is_deleting())
      let rep_obj : Map[String, Json] = Map([], capacity=3)
      rep_obj["account"] = Json::string(rep.account.value())
      rep_obj["baseline"] = encode_baseline(rep.baseline)
      rep_obj["pending"] = encode_pending(durable_pending(rep.phase))
      obj["replica"] = Json::object(rep_obj)
    }
  }
  Json::object(obj).stringify()
}

///|
pub fn decode_storage_entry(key : String, raw : String) -> Doc? {
  try {
    let json = @json.parse(raw)
    guard json is Object(obj) else { return None }
    guard (obj.get("id"), obj.get("text"), obj.get("changed_at"))
      is (Some(String(raw_id)), Some(String(text)), Some(Number(raw_at, ..))) else {
      return None
    }
    let id = DocumentId::parse(raw_id)
    let changed_at = ChangeTime::parse(raw_at)
    let (replica, lifecycle) : (Replica?, DocLifecycle) = match
      obj.get("replica") {
      None => {
        if obj.get("deleting") is Some(_) {
          return None
        }
        (None, Live)
      }
      Some(Object(rep_obj)) => {
        guard (
            rep_obj.get("account"),
            rep_obj.get("baseline"),
            rep_obj.get("pending"),
          )
          is (Some(String(raw_acc)), Some(base_json), Some(pending_json)) else {
          return None
        }
        let account = AccountId::parse(raw_acc)
        guard decode_baseline(base_json) is Some(baseline) else { return None }
        guard decode_pending(pending_json) is Some(pending) else { return None }
        let deleting = match obj.get("deleting") {
          Some(True) => true
          Some(False) => false
          _ => return None
        }
        let phase : SyncPhase = match pending {
          Some(op) => RetryWait(Some(op))
          None => Ready
        }
        let lifecycle : DocLifecycle = if deleting { Tombstone } else { Live }
        (Some({ account, baseline, phase, }), lifecycle)
      }
      _ => return None
    }
    let doc : Doc = {
      id,
      text,
      saved_text: Some(text),
      changed_at,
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
