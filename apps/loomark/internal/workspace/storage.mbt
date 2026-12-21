///|
const DB_NAME : String = "loomark"

///|
const DB_VERSION : Int32 = 3

///|
const STORE_NAME : String = "documents"

///|
const EDITING_HINT_KEY : String = "editing-document"

///|
extern "js" fn ffi_random_uuid() -> String =
  #| () => globalThis.crypto.randomUUID()

///|
extern "js" fn ffi_try_random_uuid() -> String =
  #| () => {
  #|   try {
  #|     return typeof globalThis.crypto?.randomUUID === "function"
  #|       ? globalThis.crypto.randomUUID()
  #|       : "";
  #|   } catch {
  #|     return "";
  #|   }
  #| }

///|
extern "js" fn ffi_now_ms() -> Double =
  #| () => Date.now()

///|
pub fn browser_ids() -> IdGen {
  {
    document_id: () => {
      DocumentId::parse(ffi_random_uuid()) catch {
        _ => abort("crypto.randomUUID returned invalid UUID")
      }
    },
    operation_id: () => {
      OperationId::parse(ffi_random_uuid()) catch {
        _ => abort("crypto.randomUUID returned invalid UUID")
      }
    },
  }
}

///|
pub fn fresh_document_id() -> DocumentId? {
  let raw = ffi_try_random_uuid()
  guard !raw.is_empty() else { return None }
  Some(DocumentId::parse(raw)) catch {
    _ => None
  }
}

///|
pub fn now_change_time() -> ChangeTime {
  ChangeTime::parse(ffi_now_ms()) catch {
    _ => abort("Date.now() returned invalid ChangeTime")
  }
}

///|
extern "js" fn ffi_idb_load_all(
  db_name : String,
  db_version : Int32,
  store_name : String,
  on_entry : (String, String) -> Unit,
) -> @js_async.Promise[Bool] =
  #| (dbName, dbVersion, storeName, onEntry) => new Promise(resolve => {
  #|   let settled = false;
  #|   const finish = ok => { if (!settled) { settled = true; resolve(ok); } };
  #|   let req;
  #|   try { req = indexedDB.open(dbName, dbVersion); } catch { finish(false); return; }
  #|   req.onupgradeneeded = event => {
  #|     const db = req.result;
  #|     if (event.oldVersion > 0 && event.oldVersion < 3 && db.objectStoreNames.contains(storeName)) {
  #|       db.deleteObjectStore(storeName);
  #|     }
  #|     if (!db.objectStoreNames.contains(storeName)) {
  #|       db.createObjectStore(storeName);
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
  #|   req.onupgradeneeded = event => {
  #|     const db = req.result;
  #|     if (event.oldVersion > 0 && event.oldVersion < 3 && db.objectStoreNames.contains(storeName)) {
  #|       db.deleteObjectStore(storeName);
  #|     }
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
          let ok = ffi_idb_load_all(DB_NAME, DB_VERSION, STORE_NAME, (
            key,
            value,
          ) => entries.push((key, value))).wait() catch {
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
            Some(_) => (true, local_storage_key(doc.id))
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
            None => local_storage_key(id)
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
