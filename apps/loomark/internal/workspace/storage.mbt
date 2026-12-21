///|
const DB_NAME : String = "loomark"

///|
const DB_VERSION : Int32 = 2

///|
const STORE_NAME : String = "documents"

///|
const SOURCE_KEY_PREFIX : String = "source/v1/"

///|
const REPLICA_KEY_PREFIX : String = "replica/"

///|
const REPLICA_FRAME_PREFIX : String = "loomark-replica\n"

///|
const EDITING_HINT_KEY : String = "editing-document"

///|
pub fn source_storage_key(id : DocumentId) -> String {
  SOURCE_KEY_PREFIX + id.value()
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
    None => source_storage_key(doc.id)
    Some(rep) => replica_storage_key(rep.account, doc.id)
  }
}

///|
fn encode_source(doc : Doc) -> String {
  Json::object({
    "document_id": Json::string(doc.id.value()),
    "text": Json::string(doc.text),
    "changed_at": Json::number(doc.changed_at.value()),
  }).stringify()
}

///|
fn intern_text(texts : Array[String], text : String) -> Int32 {
  for i, existing in texts {
    if existing == text {
      return i
    }
  }
  texts.push(text)
  texts.length() - 1
}

///|
fn encode_replica(rep : Replica, doc : Doc) -> String {
  let texts : Array[String] = [doc.text]
  let baseline = match rep.baseline {
    Present(rev, base_text, base_changed_at) => {
      let idx = intern_text(texts, base_text)
      Json::object({
        "kind": Json::string("present"),
        "revision": Json::number(rev.value()),
        "text": Json::number(idx.to_double()),
        "changed_at": Json::number(base_changed_at.value()),
      })
    }
    Missing => Json::object({ "kind": Json::string("missing") })
  }
  let durable_op : PendingOp? = match rep.phase {
    Staging(op) | Sending(op) | RetryWait(Some(op)) => Some(op)
    Ready
    | RetryWait(None)
    | PausedTooLarge
    | UpdateAvailable(_)
    | Diverged(_) => None
  }
  let phase = match durable_op {
    Some(op) => {
      let op_json = match op.content {
        Save(op_text, op_changed_at) => {
          let idx = intern_text(texts, op_text)
          Json::object({
            "kind": Json::string("save"),
            "operation_id": Json::string(op.id.value()),
            "base_revision": Json::number(op.base_revision),
            "text": Json::number(idx.to_double()),
            "changed_at": Json::number(op_changed_at.value()),
          })
        }
        Delete =>
          Json::object({
            "kind": Json::string("delete"),
            "operation_id": Json::string(op.id.value()),
            "base_revision": Json::number(op.base_revision),
          })
      }
      Json::object({ "kind": Json::string("sending"), "operation": op_json })
    }
    None => Json::object({ "kind": Json::string("ready") })
  }
  let state = Json::object({
    "kind": Json::string(if doc.is_deleting() { "deleting" } else { "live" }),
    "current": Json::number(0.0),
    "changed_at": Json::number(doc.changed_at.value()),
    "baseline": baseline,
    "phase": phase,
  })
  let lengths : Array[Json] = texts.map(t => {
    Json::number(t.length().to_double())
  })
  let header = Json::object({
    "account_id": Json::string(rep.account.value()),
    "document_id": Json::string(doc.id.value()),
    "generation": Json::number(0.0),
    "state": state,
    "recovery_document_id": Json::null(),
    "text_lengths": Json::array(lengths),
  }).stringify()
  let payload = StringBuilder()
  for t in texts {
    payload.write_string(t)
  }
  REPLICA_FRAME_PREFIX +
  header.length().to_string() +
  "\n" +
  header +
  payload.to_string()
}

///|
pub fn encode_doc(doc : Doc) -> String {
  match doc.replica {
    None => encode_source(doc)
    Some(rep) => encode_replica(rep, doc)
  }
}

///|
fn decode_source(key : String, raw : String) -> Doc? {
  guard key.strip_prefix(SOURCE_KEY_PREFIX) is Some(id_part) &&
    !id_part.is_empty() else {
    return None
  }
  let value = @json.parse(raw) catch { _ => return None }
  guard value is Json::Object(fields) && fields.length() == 3 else {
    return None
  }
  let raw_id = match fields.get("document_id") {
    Some(Json::String(s)) => s
    _ => return None
  }
  let text = match fields.get("text") {
    Some(Json::String(s)) => s
    _ => return None
  }
  let changed_at = match fields.get("changed_at") {
    Some(Json::Number(n, ..)) => ChangeTime::parse(n) catch { _ => return None }
    _ => return None
  }
  guard id_part.to_owned() == raw_id else { return None }
  let id = DocumentId::parse(raw_id) catch { _ => return None }
  Some({
    id,
    text,
    saved_text: Some(text),
    changed_at,
    replica: None,
    save: Saved,
    lifecycle: Live,
    edit_seq: 0,
  })
}

///|
fn parse_non_negative_int(raw : StringView) -> Int32? {
  guard !raw.is_empty() else { return None }
  if raw.length() > 1 && raw[0] == '0' {
    return None
  }
  let mut acc = 0
  for i in 0..<raw.length() {
    let ch = raw[i]
    guard ch is ('0'..<='9') else { return None }
    let digit = ch.to_int() - '0'.to_int()
    if acc > (2147483647 - digit) / 10 {
      return None
    }
    acc = acc * 10 + digit
  }
  Some(acc)
}

///|
fn json_non_negative_int(value : Json?) -> Int32? {
  match value {
    Some(Json::Number(n, ..)) if n >= 0.0 &&
      n <= 2147483647.0 &&
      @double.floor(n) == n => Some(n.to_int())
    _ => None
  }
}

///|
fn decode_baseline(value : Json?, texts : Array[String]) -> Baseline? {
  guard value is Some(Json::Object(obj)) else { return Some(Missing) }
  match obj.get("kind") {
    Some(Json::String("missing")) => Some(Missing)
    Some(Json::String("present")) => {
      let rev = match obj.get("revision") {
        Some(Json::Number(n, ..)) =>
          SavedRevision::parse(n) catch {
            _ => return None
          }
        _ => return None
      }
      let idx = match json_non_negative_int(obj.get("text")) {
        Some(i) if i < texts.length() => i
        _ => return None
      }
      let changed_at = match obj.get("changed_at") {
        Some(Json::Number(n, ..)) =>
          ChangeTime::parse(n) catch {
            _ => return None
          }
        _ => return None
      }
      Some(Present(rev, texts[idx], changed_at))
    }
    _ => None
  }
}

///|
fn decode_phase(value : Json?, texts : Array[String]) -> SyncPhase? {
  guard value is Some(Json::Object(obj)) else { return Some(Ready) }
  match obj.get("kind") {
    Some(Json::String("sending")) => {
      guard obj.get("operation") is Some(Json::Object(op_obj)) else {
        return None
      }
      let op_id = match op_obj.get("operation_id") {
        Some(Json::String(s)) =>
          OperationId::parse(s) catch {
            _ => return None
          }
        _ => return None
      }
      let base_revision = match op_obj.get("base_revision") {
        Some(Json::Number(n, ..)) if n >= 0.0 &&
          n <= 9007199254740991.0 &&
          @double.floor(n) == n => n
        _ => return None
      }
      let content : PendingContent = match op_obj.get("kind") {
        Some(Json::String("save")) => {
          let idx = match json_non_negative_int(op_obj.get("text")) {
            Some(i) if i < texts.length() => i
            _ => return None
          }
          let op_changed_at = match op_obj.get("changed_at") {
            Some(Json::Number(n, ..)) =>
              ChangeTime::parse(n) catch {
                _ => return None
              }
            _ => return None
          }
          Save(texts[idx], op_changed_at)
        }
        Some(Json::String("delete")) => Delete
        _ => return None
      }
      Some(RetryWait(Some({ id: op_id, base_revision, content, })))
    }
    Some(Json::String("ready")) => Some(Ready)
    _ => Some(Ready)
  }
}

///|
fn decode_replica(key : String, raw : String) -> Doc? {
  guard key.has_prefix(REPLICA_KEY_PREFIX) &&
    raw.strip_prefix(REPLICA_FRAME_PREFIX) is Some(rest) &&
    rest.find("\n") is Some(nl) &&
    parse_non_negative_int(rest[:nl]) is Some(header_len) else {
    return None
  }
  let header_start = nl + 1
  guard header_start + header_len <= rest.length() else { return None }
  let header_raw = rest[header_start:header_start + header_len].to_owned()
  let payload = rest[header_start + header_len:]
  let header = @json.parse(header_raw) catch { _ => return None }
  guard header is Json::Object(fields) else { return None }
  let account = match fields.get("account_id") {
    Some(Json::String(s)) => AccountId::parse(s) catch { _ => return None }
    _ => return None
  }
  let id = match fields.get("document_id") {
    Some(Json::String(s)) => DocumentId::parse(s) catch { _ => return None }
    _ => return None
  }
  guard key == replica_storage_key(account, id) else { return None }
  guard fields.get("state") is Some(Json::Object(state)) else { return None }
  let lifecycle : DocLifecycle = match state.get("kind") {
    Some(Json::String("live")) => Live
    Some(Json::String("deleting")) => Tombstone
    _ => return None
  }
  let changed_at = match state.get("changed_at") {
    Some(Json::Number(n, ..)) => ChangeTime::parse(n) catch { _ => return None }
    _ => return None
  }
  let lengths : Array[Int32] = match fields.get("text_lengths") {
    Some(Json::Array(items)) => {
      let out : Array[Int32] = []
      for item in items {
        guard json_non_negative_int(Some(item)) is Some(len) else {
          return None
        }
        out.push(len)
      }
      out
    }
    _ => return None
  }
  let texts : Array[String] = []
  let mut offset = 0
  for len in lengths {
    guard offset + len <= payload.length() else { return None }
    texts.push(payload[offset:offset + len].to_owned())
    offset += len
  }
  guard offset == payload.length() else { return None }
  let text = match lifecycle {
    Live =>
      match json_non_negative_int(state.get("current")) {
        Some(i) if i < texts.length() => texts[i]
        _ => return None
      }
    Tombstone =>
      match json_non_negative_int(state.get("current")) {
        Some(i) if i < texts.length() => texts[i]
        _ => ""
      }
    Draft | DeletingLocal => return None
  }
  let baseline = match decode_baseline(state.get("baseline"), texts) {
    Some(b) => b
    None => return None
  }
  let phase = match decode_phase(state.get("phase"), texts) {
    Some(p) => p
    None => return None
  }
  Some({
    id,
    text,
    saved_text: Some(text),
    changed_at,
    replica: Some({ account, baseline, phase, }),
    save: Saved,
    lifecycle,
    edit_seq: 0,
  })
}

///|
pub fn decode_storage_entry(key : String, raw : String) -> Doc? {
  if key.has_prefix(SOURCE_KEY_PREFIX) {
    decode_source(key, raw)
  } else if key.has_prefix(REPLICA_KEY_PREFIX) {
    decode_replica(key, raw)
  } else {
    None
  }
}

///|
fn json_at_epoch(value : Json) -> Json {
  guard value is Json::Object(fields) else { return value }
  let upgraded = fields.copy()
  upgraded["changed_at"] = 0
  Json::object(upgraded)
}

///|
fn json_kind(value : Json) -> String {
  match value {
    Json::Object(fields) =>
      match fields.get("kind") {
        Some(Json::String(k)) => k
        _ => ""
      }
    _ => ""
  }
}

///|
fn upgrade_v1_state(state : Json) -> Json {
  guard state is Json::Object(fields) &&
    fields.get("kind") is Some(Json::String("live" | "deleting")) else {
    return state
  }
  let upgraded = fields.copy()
  upgraded["changed_at"] = 0
  if fields.get("baseline") is Some(baseline) &&
    json_kind(baseline) == "present" {
    upgraded["baseline"] = json_at_epoch(baseline)
  }
  if fields.get("phase") is Some(Json::Object(phase)) {
    let next = phase.copy()
    if phase.get("remote") is Some(remote) && json_kind(remote) == "present" {
      next["remote"] = json_at_epoch(remote)
    }
    if phase.get("operation") is Some(operation) &&
      json_kind(operation) == "save" {
      next["operation"] = json_at_epoch(operation)
    }
    upgraded["phase"] = Json::object(next)
  }
  Json::object(upgraded)
}

///|
fn upgrade_storage_record(
  old_version : Int32,
  key : String,
  value : String,
) -> String? {
  guard old_version < 2 else { return None }
  if key.has_prefix(SOURCE_KEY_PREFIX) {
    let json = @json.parse(value) catch { _ => return None }
    guard json is Json::Object(fields) &&
      fields.length() == 2 &&
      fields.contains("document_id") &&
      fields.contains("text") else {
      return None
    }
    Some(json_at_epoch(json).stringify())
  } else if key.has_prefix(REPLICA_KEY_PREFIX) {
    guard value.strip_prefix(REPLICA_FRAME_PREFIX) is Some(rest) &&
      rest.find("\n") is Some(nl) &&
      parse_non_negative_int(rest[:nl]) is Some(header_len) else {
      return None
    }
    let header_start = nl + 1
    guard header_start + header_len <= rest.length() else { return None }
    let header = @json.parse(
      rest[header_start:header_start + header_len].to_owned(),
    ) catch {
      _ => return None
    }
    guard header is Json::Object(fields) && fields.get("state") is Some(state) else {
      return None
    }
    let upgraded = fields.copy()
    upgraded["state"] = upgrade_v1_state(state)
    let encoded_header = Json::object(upgraded).stringify()
    Some(
      REPLICA_FRAME_PREFIX +
      encoded_header.length().to_string() +
      "\n" +
      encoded_header +
      rest[header_start + header_len:].to_owned(),
    )
  } else {
    None
  }
}

///|
extern "js" fn ffi_idb_load_all(
  db_name : String,
  db_version : Int32,
  store_name : String,
  on_upgrade : (Int32, String, String, (String) -> Unit) -> Unit,
  on_entry : (String, String) -> Unit,
) -> @js_async.Promise[Bool] =
  #| (dbName, dbVersion, storeName, onUpgrade, onEntry) => new Promise(resolve => {
  #|   let settled = false;
  #|   const finish = ok => { if (!settled) { settled = true; resolve(ok); } };
  #|   let req;
  #|   try { req = indexedDB.open(dbName, dbVersion); } catch { finish(false); return; }
  #|   req.onupgradeneeded = event => {
  #|     const db = req.result;
  #|     const tx = req.transaction;
  #|     if (!db.objectStoreNames.contains(storeName)) {
  #|       db.createObjectStore(storeName);
  #|       return;
  #|     }
  #|     if (event.oldVersion < 2) {
  #|       const cur = tx.objectStore(storeName).openCursor();
  #|       cur.onsuccess = () => {
  #|         const c = cur.result;
  #|         if (!c) return;
  #|         try {
  #|           if (typeof c.key === "string" && typeof c.value === "string") {
  #|             let next = null;
  #|             onUpgrade(event.oldVersion, c.key, c.value, v => { next = v; });
  #|             if (next !== null) c.update(next);
  #|           }
  #|           c.continue();
  #|         } catch {
  #|           tx.abort();
  #|         }
  #|       };
  #|     }
  #|   };
  #|   req.onerror = () => finish(false);
  #|   req.onsuccess = () => {
  #|     const db = req.result;
  #|     db.onversionchange = () => db.close();
  #|     try {
  #|       const tx = db.transaction(storeName, "readonly");
  #|       tx.oncomplete = () => { db.close(); finish(true); };
  #|       tx.onerror = () => { db.close(); finish(false); };
  #|       tx.onabort = () => { db.close(); finish(false); };
  #|       const cur = tx.objectStore(storeName).openCursor();
  #|       cur.onsuccess = () => {
  #|         const c = cur.result;
  #|         if (!c) return;
  #|         if (typeof c.key === "string" && typeof c.value === "string") {
  #|           onEntry(c.key, c.value);
  #|         }
  #|         c.continue();
  #|       };
  #|       cur.onerror = () => { try { db.close(); } catch {} finish(false); };
  #|     } catch {
  #|       try { db.close(); } catch {}
  #|       finish(false);
  #|     }
  #|   };
  #| })

///|
extern "js" fn ffi_idb_write(
  db_name : String,
  db_version : Int32,
  store_name : String,
  key : String,
  has_value : Bool,
  value : String,
  has_delete_also : Bool,
  delete_also : String,
) -> @js_async.Promise[Bool] =
  #| (dbName, dbVersion, storeName, key, hasValue, value, hasDeleteAlso, deleteAlso) => new Promise(resolve => {
  #|   let settled = false;
  #|   const finish = ok => { if (!settled) { settled = true; resolve(ok); } };
  #|   let req;
  #|   try { req = indexedDB.open(dbName, dbVersion); } catch { finish(false); return; }
  #|   req.onupgradeneeded = () => {
  #|     const db = req.result;
  #|     if (!db.objectStoreNames.contains(storeName)) db.createObjectStore(storeName);
  #|   };
  #|   req.onerror = () => finish(false);
  #|   req.onsuccess = () => {
  #|     const db = req.result;
  #|     db.onversionchange = () => db.close();
  #|     try {
  #|       const tx = db.transaction(storeName, "readwrite");
  #|       tx.oncomplete = () => { db.close(); finish(true); };
  #|       tx.onerror = () => { db.close(); finish(false); };
  #|       tx.onabort = () => { db.close(); finish(false); };
  #|       const store = tx.objectStore(storeName);
  #|       if (!hasValue) store.delete(key); else store.put(value, key);
  #|       if (hasDeleteAlso) store.delete(deleteAlso);
  #|     } catch {
  #|       try { db.close(); } catch {}
  #|       finish(false);
  #|     }
  #|   };
  #| })

///|
extenum @cmd.Extension += {
  OpenStorage((Result[StoredWorkspace, OpenFailure]) -> @cmd.Cmd)
  PutDoc(Doc, (Bool) -> @cmd.Cmd)
  RemoveDoc(DocumentId, AccountId?, (Bool) -> @cmd.Cmd)
  PutHint(DocumentId)
}

///|
let storage_op : @cmd.Op = @cmd.Op()
  ..on_debug(ext => {
    match ext {
      OpenStorage(_) => @debug.Repr("WorkspaceOpen")
      PutDoc(_, _) => @debug.Repr("WorkspacePut")
      RemoveDoc(_, _, _) => @debug.Repr("WorkspaceDelete")
      PutHint(_) => @debug.Repr("WorkspaceHint")
      _ => raise @cmd.Unhandled
    }
  })
  ..on_invoke((ext, _) => {
    match ext {
      OpenStorage(done) =>
        @cmd.Async(() => {
          let entries : Array[(String, String)] = []
          let ok = ffi_idb_load_all(
            DB_NAME,
            DB_VERSION,
            STORE_NAME,
            (old_version, key, value, replace) => {
              if upgrade_storage_record(old_version, key, value) is Some(next) {
                replace(next)
              }
            },
            (key, value) => entries.push((key, value)),
          ).wait() catch {
            _ => return done(Err(StorageUnavailable))
          }
          guard ok else { return done(Err(StorageUnavailable)) }
          let docs : Array[Doc] = []
          let mut editing_hint : DocumentId? = None
          for entry in entries {
            let (k, v) = entry
            if k == EDITING_HINT_KEY {
              editing_hint = Some(DocumentId::parse(v)) catch { _ => None }
            } else if decode_storage_entry(k, v) is Some(doc) {
              docs.push(doc)
            }
          }
          done(Ok({ docs, editing_hint, }))
        })
      PutDoc(doc, done) =>
        @cmd.Async(() => {
          let key = doc_storage_key(doc)
          let (has_delete_also, delete_also) = match doc.replica {
            Some(_) => (true, source_storage_key(doc.id))
            None => (false, "")
          }
          let ok = ffi_idb_write(
            DB_NAME,
            DB_VERSION,
            STORE_NAME,
            key,
            true,
            encode_doc(doc),
            has_delete_also,
            delete_also,
          ).wait() catch {
            _ => false
          }
          done(ok)
        })
      RemoveDoc(id, account, done) =>
        @cmd.Async(() => {
          let key = match account {
            Some(acc) => replica_storage_key(acc, id)
            None => source_storage_key(id)
          }
          let ok = ffi_idb_write(
            DB_NAME,
            DB_VERSION,
            STORE_NAME,
            key,
            false,
            "",
            false,
            "",
          ).wait() catch {
            _ => false
          }
          done(ok)
        })
      PutHint(id) =>
        @cmd.Async(() => {
          let _ = ffi_idb_write(
            DB_NAME,
            DB_VERSION,
            STORE_NAME,
            EDITING_HINT_KEY,
            true,
            id.value(),
            false,
            "",
          ).wait() catch {
            _ => false
          }
          @cmd.none
        })
      _ => raise @cmd.Unhandled
    }
  })

///|
pub fn open_storage(
  emit : @cmd.Emit[Result[StoredWorkspace, OpenFailure]],
) -> @cmd.Cmd {
  storage_op.request(OpenStorage(r => emit(r)))
}

///|
pub fn save_doc(doc : Doc, emit : @cmd.Emit[Bool]) -> @cmd.Cmd {
  storage_op.request(PutDoc(doc, ok => emit(ok)))
}

///|
pub fn delete_doc(
  id : DocumentId,
  emit : @cmd.Emit[Bool],
  account? : AccountId,
) -> @cmd.Cmd {
  storage_op.request(RemoveDoc(id, account, ok => emit(ok)))
}

///|
pub fn save_editing_hint(id : DocumentId) -> @cmd.Cmd {
  storage_op.request(PutHint(id))
}
