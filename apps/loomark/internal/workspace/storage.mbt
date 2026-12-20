///|
const DB_NAME : String = "loomark_v3"

///|
const STORE_NAME : String = "docs"

///|
const EDITING_HINT_KEY : String = "__editing_hint__"

///|
#derive(ToJson, @json.FromJson)
priv enum StoredSync {
  SLocal
  SSynced(SavedRevision, String)
  SUpdateAvailable(SavedRevision?, RemoteDocument)
  SDiverged(SavedRevision?, RemoteDocument)
}

///|
#derive(ToJson, @json.FromJson)
priv struct StoredDoc {
  id : DocumentId
  text : String
  changed_at : ChangeTime
  account : AccountId?
  sync : StoredSync
  deleting : Bool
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
pub fn encode_doc(doc : Doc) -> String {
  let stored : StoredDoc = {
    id: doc.id,
    text: doc.text,
    changed_at: doc.changed_at,
    account: doc.account,
    sync: StoredSync::from_sync(doc.sync),
    deleting: doc.deleting,
  }
  ToJson::to_json(stored).stringify()
}

///|
pub fn decode_doc(raw : String) -> Doc? {
  try {
    let stored : StoredDoc = @json.from_json(@json.parse(raw))
    Some({
      id: stored.id,
      text: stored.text,
      changed_at: stored.changed_at,
      account: stored.account,
      sync: stored.sync.to_sync(),
      save: Saved,
      deleting: stored.deleting,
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
  store_name : String,
  key : String,
  value : String?,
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
  #|     const store = tx.objectStore(storeName);
  #|     if (value === undefined) store.delete(key); else store.put(value, key);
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
          let ok = ffi_idb_write(
            DB_NAME,
            STORE_NAME,
            doc.id.value(),
            Some(encode_doc(doc)),
          ).wait() catch {
            _ => false
          }
          done(ok)
        })
      RemoveDoc(id, done) =>
        @cmd.Async(() => {
          let ok = ffi_idb_write(DB_NAME, STORE_NAME, id.value(), None).wait() catch {
            _ => false
          }
          done(ok)
        })
      PutHint(id) =>
        @cmd.Async(() => {
          let _ = ffi_idb_write(
            DB_NAME,
            STORE_NAME,
            EDITING_HINT_KEY,
            Some(id.value()),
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
pub fn delete_doc(id : DocumentId, emit : @cmd.Emit[Bool]) -> @cmd.Cmd {
  storage_op.request(RemoveDoc(id, ok => emit(ok)))
}

///|
pub fn save_editing_hint(id : DocumentId) -> @cmd.Cmd {
  storage_op.request(PutHint(id))
}
