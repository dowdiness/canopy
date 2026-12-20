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
#derive(ToJson, @json.FromJson)
priv enum StoredSync {
  SLocal
  SSynced(SavedRevision, String)
  SUpdateAvailable(SavedRevision?, RemoteDocument)
  SDiverged(SavedRevision?, RemoteDocument)
}

///|
fn StoredSync::from_sync(sync : SyncState) -> StoredSync {
  match sync {
    Local => SLocal
    Synced(rev, text) => SSynced(rev, text)
    Pending(Some(r), Some(t), _) | Failed(Some(r), Some(t), _, _) =>
      SSynced(r, t)
    Pending(_, _, _) | Failed(_, _, _, _) => SLocal
    UpdateAvailable(rev, remote) => SUpdateAvailable(rev, remote)
    Diverged(rev, remote) => SDiverged(rev, remote)
  }
}

///|
fn StoredSync::to_sync(self : StoredSync) -> SyncState {
  match self {
    SLocal => Local
    SSynced(rev, text) => Synced(rev, text)
    SUpdateAvailable(rev, remote) => UpdateAvailable(rev, remote)
    SDiverged(rev, remote) => Diverged(rev, remote)
  }
}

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
  match doc.account {
    None => source_storage_key(doc.id)
    Some(acc) => replica_storage_key(acc, doc.id)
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
fn encode_replica(account : AccountId, doc : Doc) -> String {
  let state = Json::object({
    "kind": Json::string(if doc.deleting { "deleting" } else { "live" }),
    "current": Json::number(0.0),
    "changed_at": Json::number(doc.changed_at.value()),
    "baseline": Json::object({ "kind": Json::string("missing") }),
    "phase": Json::object({ "kind": Json::string("ready") }),
  })
  let header = Json::object({
    "account_id": Json::string(account.value()),
    "document_id": Json::string(doc.id.value()),
    "generation": Json::number(0.0),
    "state": state,
    "workspace_sync": ToJson::to_json(StoredSync::from_sync(doc.sync)),
    "recovery_document_id": Json::null(),
    "text_lengths": Json::array([Json::number(doc.text.length().to_double())]),
  }).stringify()
  REPLICA_FRAME_PREFIX + header.length().to_string() + "\n" + header + doc.text
}

///|
pub fn encode_doc(doc : Doc) -> String {
  match doc.account {
    None => encode_source(doc)
    Some(acc) => encode_replica(acc, doc)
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
    changed_at,
    account: None,
    sync: Local,
    save: Saved,
    deleting: false,
    ephemeral: false,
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
  let deleting = match state.get("kind") {
    Some(Json::String("live")) => false
    Some(Json::String("deleting")) => true
    _ => return None
  }
  let current = match json_non_negative_int(state.get("current")) {
    Some(i) => i
    None => return None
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
  guard current < lengths.length() else { return None }
  let mut offset = 0
  for i in 0..<current {
    offset += lengths[i]
  }
  let text_len = lengths[current]
  guard offset + text_len <= payload.length() else { return None }
  let text = payload[offset:offset + text_len].to_owned()
  let sync : SyncState = match fields.get("workspace_sync") {
    Some(ws_json) => {
      let stored : StoredSync = @json.from_json(ws_json) catch {
        _ => return None
      }
      stored.to_sync()
    }
    None => Local
  }
  Some({
    id,
    text,
    changed_at,
    account: Some(account),
    sync,
    save: Saved,
    deleting,
    ephemeral: false,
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
extern "js" fn ffi_idb_load_all(
  db_name : String,
  db_version : Int32,
  store_name : String,
) -> @js_async.Promise[Array[(String, String)]?] =
  #| (dbName, dbVersion, storeName) => new Promise(resolve => {
  #|   let req;
  #|   try { req = indexedDB.open(dbName, dbVersion); } catch { resolve(undefined); return; }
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
  #|           if (typeof c.key === "string" && c.key.startsWith("source/v1/") && typeof c.value === "string") {
  #|             const parsed = JSON.parse(c.value);
  #|             if (parsed && typeof parsed === "object" && Object.keys(parsed).length === 2
  #|                 && "document_id" in parsed && "text" in parsed) {
  #|               c.update(JSON.stringify({ ...parsed, changed_at: 0 }));
  #|             }
  #|           }
  #|           c.continue();
  #|         } catch {
  #|           tx.abort();
  #|         }
  #|       };
  #|     }
  #|   };
  #|   req.onerror = () => resolve(undefined);
  #|   req.onsuccess = () => {
  #|     const db = req.result;
  #|     const tx = db.transaction(storeName, "readonly");
  #|     const entries = [];
  #|     const cur = tx.objectStore(storeName).openCursor();
  #|     cur.onsuccess = () => {
  #|       const c = cur.result;
  #|       if (!c) { db.close(); resolve(entries); return; }
  #|       if (typeof c.key === "string" && typeof c.value === "string") {
  #|         entries.push({ _0: c.key, _1: c.value });
  #|       }
  #|       c.continue();
  #|     };
  #|     cur.onerror = () => { db.close(); resolve(undefined); };
  #|   };
  #| })

///|
extern "js" fn ffi_idb_write(
  db_name : String,
  db_version : Int32,
  store_name : String,
  key : String,
  value : String?,
  delete_also : String?,
) -> @js_async.Promise[Bool] =
  #| (dbName, dbVersion, storeName, key, value, deleteAlso) => new Promise(resolve => {
  #|   let req;
  #|   try { req = indexedDB.open(dbName, dbVersion); } catch { resolve(false); return; }
  #|   req.onupgradeneeded = () => {
  #|     const db = req.result;
  #|     if (!db.objectStoreNames.contains(storeName)) db.createObjectStore(storeName);
  #|   };
  #|   req.onerror = () => resolve(false);
  #|   req.onsuccess = () => {
  #|     const db = req.result;
  #|     const tx = db.transaction(storeName, "readwrite");
  #|     const store = tx.objectStore(storeName);
  #|     if (value === undefined) store.delete(key); else store.put(value, key);
  #|     if (deleteAlso !== undefined) store.delete(deleteAlso);
  #|     tx.oncomplete = () => { db.close(); resolve(true); };
  #|     tx.onerror = () => { db.close(); resolve(false); };
  #|     tx.onabort = () => { db.close(); resolve(false); };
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
          let loaded = ffi_idb_load_all(DB_NAME, DB_VERSION, STORE_NAME).wait() catch {
            _ => return done(Err(StorageUnavailable))
          }
          guard loaded is Some(entries) else {
            return done(Err(StorageUnavailable))
          }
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
          let delete_also = match doc.account {
            Some(_) => Some(source_storage_key(doc.id))
            None => None
          }
          let ok = ffi_idb_write(
            DB_NAME,
            DB_VERSION,
            STORE_NAME,
            key,
            Some(encode_doc(doc)),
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
            None,
            None,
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
            Some(id.value()),
            None,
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
