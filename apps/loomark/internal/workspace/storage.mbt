///|
const DB_NAME : String = "loomark_v3"

///|
const STORE_NAME : String = "docs"

///|
const EDITING_HINT_KEY : String = "__editing_hint__"

///|
fn encode_sync(sync : SyncState) -> Json {
  match sync {
    Local => { "kind": "local" }
    Synced(rev, text) =>
      { "kind": "synced", "revision": Json(rev.value()), "text": Json(text) }
    Pending(rev, text, _) | Failed(rev, text, _) =>
      match (rev, text) {
        (Some(r), Some(t)) =>
          { "kind": "synced", "revision": Json(r.value()), "text": Json(t) }
        _ => { "kind": "local" }
      }
    UpdateAvailable(rev, remote) =>
      {
        "kind": "update",
        "revision": rev.map_or(Json::null(), r => Json(r.value())),
        "remote": encode_remote(remote),
      }
    Diverged(rev, remote) =>
      {
        "kind": "diverged",
        "revision": rev.map_or(Json::null(), r => Json(r.value())),
        "remote": encode_remote(remote),
      }
  }
}

///|
fn encode_remote(remote : RemoteDocument) -> Json {
  match remote {
    Missing => { "kind": "missing" }
    Present(rev, text, at) =>
      {
        "kind": "present",
        "revision": Json(rev.value()),
        "text": Json(text),
        "changed_at": Json(at.value()),
      }
    Deleted(rev) => { "kind": "deleted", "revision": Json(rev.value()) }
  }
}

///|
fn decode_remote(value : Json) -> RemoteDocument raise {
  guard value is Object(f) else { raise InvalidValue::InvalidRevision }
  match f {
    { "kind": "missing", .. } => Missing
    {
      "kind": "present",
      "revision": Number(r, ..),
      "text": String(text),
      "changed_at": Number(at, ..),
      ..
    } => Present(SavedRevision::parse(r), text, ChangeTime::parse(at))
    { "kind": "deleted", "revision": Number(r, ..), .. } =>
      Deleted(SavedRevision::parse(r))
    _ => raise InvalidValue::InvalidRevision
  }
}

///|
fn decode_sync(value : Json) -> SyncState raise {
  guard value is Object(f) else { raise InvalidValue::InvalidRevision }
  match f {
    { "kind": "local", .. } => Local
    { "kind": "synced", "revision": Number(r, ..), "text": String(text), .. } =>
      Synced(SavedRevision::parse(r), text)
    { "kind": "update", "revision": rev_j, "remote": rem_j, .. } => {
      let rev = match rev_j {
        Number(r, ..) => Some(SavedRevision::parse(r))
        _ => None
      }
      UpdateAvailable(rev, decode_remote(rem_j))
    }
    { "kind": "diverged", "revision": rev_j, "remote": rem_j, .. } => {
      let rev = match rev_j {
        Number(r, ..) => Some(SavedRevision::parse(r))
        _ => None
      }
      Diverged(rev, decode_remote(rem_j))
    }
    _ => Local
  }
}

///|
pub fn encode_doc(doc : Doc) -> String {
  (
    {
      "id": Json(doc.id.value()),
      "text": Json(doc.text),
      "changed_at": Json(doc.changed_at.value()),
      "account": doc.account.map_or(Json::null(), a => Json(a.value())),
      "sync": encode_sync(doc.sync),
      "deleting": Json(doc.deleting),
    } : Json).stringify()
}

///|
pub fn decode_doc(raw : String) -> Doc? {
  try {
    guard @json.parse(raw) is Object(f) &&
      f
      is {
        "id": String(id_s),
        "text": String(text),
        "changed_at": Number(at, ..),
        "account": acc_j,
        "sync": sync_j,
        "deleting": deleting_j,
        ..
      } else {
      return None
    }
    let account = match acc_j {
      String(s) => Some(AccountId::parse(s))
      Null => None
      _ => return None
    }
    let deleting = deleting_j is True
    Some({
      id: DocumentId::parse(id_s),
      text,
      changed_at: ChangeTime::parse(at),
      account,
      sync: decode_sync(sync_j),
      save: Saved,
      deleting,
      ephemeral: false,
    })
  } catch {
    _ => None
  }
}

///|
extern "js" fn ffi_idb_load_all(
  db_name : String,
  store_name : String,
) -> @js_async.Promise[Array[(String, String)]?] =
  #| (dbName, storeName) => new Promise(resolve => {
  #|   let req;
  #|   try { req = indexedDB.open(dbName, 1); } catch { resolve(undefined); return; }
  #|   req.onupgradeneeded = () => {
  #|     const db = req.result;
  #|     if (!db.objectStoreNames.contains(storeName)) db.createObjectStore(storeName);
  #|   };
  #|   req.onerror = () => resolve(undefined);
  #|   req.onsuccess = () => {
  #|     const db = req.result;
  #|     const tx = db.transaction(storeName, "readonly");
  #|     const store = tx.objectStore(storeName);
  #|     const entries = [];
  #|     const cur = store.openCursor();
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
extern "js" fn ffi_idb_put(
  db_name : String,
  store_name : String,
  key : String,
  value : String,
) -> @js_async.Promise[Bool] =
  #| (dbName, storeName, key, value) => new Promise(resolve => {
  #|   let req;
  #|   try { req = indexedDB.open(dbName, 1); } catch { resolve(false); return; }
  #|   req.onupgradeneeded = () => {
  #|     const db = req.result;
  #|     if (!db.objectStoreNames.contains(storeName)) db.createObjectStore(storeName);
  #|   };
  #|   req.onerror = () => resolve(false);
  #|   req.onsuccess = () => {
  #|     const db = req.result;
  #|     const tx = db.transaction(storeName, "readwrite");
  #|     tx.objectStore(storeName).put(value, key);
  #|     tx.oncomplete = () => { db.close(); resolve(true); };
  #|     tx.onerror = () => { db.close(); resolve(false); };
  #|     tx.onabort = () => { db.close(); resolve(false); };
  #|   };
  #| })

///|
extern "js" fn ffi_idb_delete(
  db_name : String,
  store_name : String,
  key : String,
) -> @js_async.Promise[Bool] =
  #| (dbName, storeName, key) => new Promise(resolve => {
  #|   let req;
  #|   try { req = indexedDB.open(dbName, 1); } catch { resolve(false); return; }
  #|   req.onupgradeneeded = () => {
  #|     const db = req.result;
  #|     if (!db.objectStoreNames.contains(storeName)) db.createObjectStore(storeName);
  #|   };
  #|   req.onerror = () => resolve(false);
  #|   req.onsuccess = () => {
  #|     const db = req.result;
  #|     const tx = db.transaction(storeName, "readwrite");
  #|     tx.objectStore(storeName).delete(key);
  #|     tx.oncomplete = () => { db.close(); resolve(true); };
  #|     tx.onerror = () => { db.close(); resolve(false); };
  #|     tx.onabort = () => { db.close(); resolve(false); };
  #|   };
  #| })

///|
extenum @cmd.Extension += {
  OpenStorage((Result[StoredWorkspace, OpenFailure]) -> @cmd.Cmd)
  PutDoc(Doc, (Bool) -> @cmd.Cmd)
  RemoveDoc(DocumentId, (Bool) -> @cmd.Cmd)
  PutHint(DocumentId)
}

///|
let storage_op : @cmd.Op = @cmd.Op()
  ..on_debug(ext => {
    match ext {
      OpenStorage(_) => @debug.Repr("WorkspaceOpen")
      PutDoc(_, _) => @debug.Repr("WorkspacePut")
      RemoveDoc(_, _) => @debug.Repr("WorkspaceDelete")
      PutHint(_) => @debug.Repr("WorkspaceHint")
      _ => raise @cmd.Unhandled
    }
  })
  ..on_invoke((ext, _) => {
    match ext {
      OpenStorage(done) =>
        @cmd.Async(() => {
          let loaded = ffi_idb_load_all(DB_NAME, STORE_NAME).wait() catch {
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
            } else if decode_doc(v) is Some(doc) {
              docs.push(doc)
            }
          }
          done(Ok({ docs, editing_hint, }))
        })
      PutDoc(doc, done) =>
        @cmd.Async(() => {
          let ok = ffi_idb_put(
            DB_NAME,
            STORE_NAME,
            doc.id.value(),
            encode_doc(doc),
          ).wait() catch {
            _ => false
          }
          done(ok)
        })
      RemoveDoc(id, done) =>
        @cmd.Async(() => {
          let ok = ffi_idb_delete(DB_NAME, STORE_NAME, id.value()).wait() catch {
            _ => false
          }
          done(ok)
        })
      PutHint(id) =>
        @cmd.Async(() => {
          let _ = ffi_idb_put(DB_NAME, STORE_NAME, EDITING_HINT_KEY, id.value()).wait() catch {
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
pub fn delete_doc(id : DocumentId, emit : @cmd.Emit[Bool]) -> @cmd.Cmd {
  storage_op.request(RemoveDoc(id, ok => emit(ok)))
}

///|
pub fn save_editing_hint(id : DocumentId) -> @cmd.Cmd {
  storage_op.request(PutHint(id))
}
