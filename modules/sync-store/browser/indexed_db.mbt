///|
pub struct IndexedDbStorage {
  priv db_name : String
  priv db_version : Int32
  priv reset_before_version : Int32
  priv store_name : String
}

///|
/// Create an IndexedDB storage driver.
/// By default (`reset_before_version = 0`), schema upgrades preserve all
/// existing object stores and records. Callers that intentionally want a
/// clean-break wipe of older schema versions can opt in explicitly.
pub fn IndexedDbStorage::IndexedDbStorage(
  db_name~ : String,
  db_version~ : Int32 = 1,
  reset_before_version~ : Int32 = 0,
  store_name~ : String = "documents",
) -> IndexedDbStorage {
  { db_name, db_version, reset_before_version, store_name, }
}

///|
extern "js" fn ffi_idb_load_all(
  db_name : String,
  db_version : Int32,
  reset_before_version : Int32,
  store_name : String,
  on_entry : (String, String) -> Unit,
) -> @js_async.Promise[Bool] =
  #| (dbName, dbVersion, resetBeforeVersion, storeName, onEntry) => new Promise(resolve => {
  #|   let req;
  #|   try { req = indexedDB.open(dbName, dbVersion); } catch { resolve(false); return; }
  #|   req.onupgradeneeded = event => {
  #|     const db = req.result;
  #|     if (resetBeforeVersion > 0 && event.oldVersion > 0 && event.oldVersion < resetBeforeVersion && db.objectStoreNames.contains(storeName)) {
  #|       db.deleteObjectStore(storeName);
  #|     }
  #|     if (!db.objectStoreNames.contains(storeName)) {
  #|       db.createObjectStore(storeName);
  #|     }
  #|   };
  #|   req.onerror = () => resolve(false);
  #|   req.onsuccess = () => {
  #|     const db = req.result;
  #|     db.onversionchange = () => db.close();
  #|     let settled = false;
  #|     const finish = ok => { if (!settled) { settled = true; try { db.close(); } catch {} resolve(ok); } };
  #|     try {
  #|       const tx = db.transaction(storeName, "readonly");
  #|       tx.oncomplete = () => finish(true);
  #|       tx.onerror = () => finish(false);
  #|       tx.onabort = () => finish(false);
  #|       const cur = tx.objectStore(storeName).openCursor();
  #|       cur.onsuccess = () => {
  #|         const c = cur.result;
  #|         if (!c) return;
  #|         if (typeof c.key === "string" && typeof c.value === "string") {
  #|           onEntry(c.key, c.value);
  #|         }
  #|         c.continue();
  #|       };
  #|       cur.onerror = () => finish(false);
  #|     } catch {
  #|       finish(false);
  #|     }
  #|   };
  #| })

///|
extern "js" fn ffi_idb_get_entry(
  db_name : String,
  db_version : Int32,
  reset_before_version : Int32,
  store_name : String,
  key : String,
  on_value : (String) -> Unit,
) -> @js_async.Promise[Bool] =
  #| (dbName, dbVersion, resetBeforeVersion, storeName, key, onValue) => new Promise(resolve => {
  #|   let req;
  #|   try { req = indexedDB.open(dbName, dbVersion); } catch { resolve(false); return; }
  #|   req.onupgradeneeded = event => {
  #|     const db = req.result;
  #|     if (resetBeforeVersion > 0 && event.oldVersion > 0 && event.oldVersion < resetBeforeVersion && db.objectStoreNames.contains(storeName)) {
  #|       db.deleteObjectStore(storeName);
  #|     }
  #|     if (!db.objectStoreNames.contains(storeName)) {
  #|       db.createObjectStore(storeName);
  #|     }
  #|   };
  #|   req.onerror = () => resolve(false);
  #|   req.onsuccess = () => {
  #|     const db = req.result;
  #|     db.onversionchange = () => db.close();
  #|     let settled = false;
  #|     const finish = ok => { if (!settled) { settled = true; try { db.close(); } catch {} resolve(ok); } };
  #|     try {
  #|       const tx = db.transaction(storeName, "readonly");
  #|       tx.oncomplete = () => finish(true);
  #|       tx.onerror = () => finish(false);
  #|       tx.onabort = () => finish(false);
  #|       const getReq = tx.objectStore(storeName).get(key);
  #|       getReq.onsuccess = () => {
  #|         if (typeof getReq.result === "string") {
  #|           onValue(getReq.result);
  #|         }
  #|       };
  #|       getReq.onerror = () => finish(false);
  #|     } catch {
  #|       finish(false);
  #|     }
  #|   };
  #| })

///|
/// Execute an atomic batch of puts and deletes in a single IndexedDB readwrite
/// transaction. Any error or synchronous exception aborts the transaction.
extern "js" fn ffi_idb_mutate(
  db_name : String,
  db_version : Int32,
  reset_before_version : Int32,
  store_name : String,
  put_keys : FixedArray[String],
  put_values : FixedArray[String],
  delete_keys : FixedArray[String],
) -> @js_async.Promise[Bool] =
  #| (dbName, dbVersion, resetBeforeVersion, storeName, putKeys, putValues, deleteKeys) => new Promise(resolve => {
  #|   let req;
  #|   try { req = indexedDB.open(dbName, dbVersion); } catch { resolve(false); return; }
  #|   req.onupgradeneeded = event => {
  #|     const db = req.result;
  #|     if (resetBeforeVersion > 0 && event.oldVersion > 0 && event.oldVersion < resetBeforeVersion && db.objectStoreNames.contains(storeName)) {
  #|       db.deleteObjectStore(storeName);
  #|     }
  #|     if (!db.objectStoreNames.contains(storeName)) {
  #|       db.createObjectStore(storeName);
  #|     }
  #|   };
  #|   req.onerror = () => resolve(false);
  #|   req.onsuccess = () => {
  #|     const db = req.result;
  #|     db.onversionchange = () => db.close();
  #|     let settled = false;
  #|     const finish = ok => { if (!settled) { settled = true; try { db.close(); } catch {} resolve(ok); } };
  #|     let tx;
  #|     try {
  #|       tx = db.transaction(storeName, "readwrite");
  #|       tx.oncomplete = () => finish(true);
  #|       tx.onerror = () => finish(false);
  #|       tx.onabort = () => finish(false);
  #|       const store = tx.objectStore(storeName);
  #|       for (let i = 0; i < putKeys.length; i++) {
  #|         store.put(putValues[i], putKeys[i]);
  #|       }
  #|       for (let i = 0; i < deleteKeys.length; i++) {
  #|         store.delete(deleteKeys[i]);
  #|       }
  #|     } catch {
  #|       try { tx?.abort(); } catch {}
  #|       finish(false);
  #|     }
  #|   };
  #| })

///|
async fn IndexedDbStorage::mutate(
  self : Self,
  put_keys : FixedArray[String],
  put_values : FixedArray[String],
  delete_keys : FixedArray[String],
) -> Bool noraise {
  ffi_idb_mutate(
    self.db_name,
    self.db_version,
    self.reset_before_version,
    self.store_name,
    put_keys,
    put_values,
    delete_keys,
  ).wait() catch {
    _ => false
  }
}

///|
/// Read an arbitrary string entry from the underlying object store.
/// Returns `None` if the key is missing, non-string, or storage is unavailable.
pub async fn IndexedDbStorage::get_entry(
  self : Self,
  key : String,
) -> String? noraise {
  let mut result : String? = None
  let ok = ffi_idb_get_entry(
    self.db_name,
    self.db_version,
    self.reset_before_version,
    self.store_name,
    key,
    v => result = Some(v),
  ).wait() catch {
    _ => return None
  }
  if ok {
    result
  } else {
    None
  }
}

///|
/// Write an arbitrary string entry to the underlying object store.
pub async fn IndexedDbStorage::put_entry(
  self : Self,
  key : String,
  value : String,
) -> Bool noraise {
  self.mutate([key], [value], [])
}

///|
pub impl @core.StorageDriver for IndexedDbStorage with fn open(self) {
  let entries : Array[(String, String)] = []
  let ok = ffi_idb_load_all(
    self.db_name,
    self.db_version,
    self.reset_before_version,
    self.store_name,
    (key, value) => entries.push((key, value)),
  ).wait() catch {
    _ => return Err(@core.OpenFailure::StorageUnavailable)
  }
  guard ok else { return Err(@core.OpenFailure::StorageUnavailable) }
  let docs : Array[@core.Doc] = []
  for entry in entries {
    let (k, v) = entry
    if @core.decode_storage_entry(k, v) is Some(doc) {
      docs.push(doc)
    }
  }
  Ok(docs)
}

///|
pub impl @core.StorageDriver for IndexedDbStorage with fn save_doc(self, doc) {
  let deletes : FixedArray[String] = match @core.superseded_storage_key(doc) {
    Some(old_key) => [old_key]
    None => []
  }
  self.mutate([@core.doc_storage_key(doc)], [@core.encode_doc(doc)], deletes)
}

///|
pub impl @core.StorageDriver for IndexedDbStorage with fn commit_fork(
  self,
  recovery,
  adopted,
) {
  let deletes : FixedArray[String] = match
    @core.superseded_storage_key(adopted) {
    Some(old_key) => [old_key]
    None => []
  }
  self.mutate(
    [@core.doc_storage_key(recovery), @core.doc_storage_key(adopted)],
    [@core.encode_doc(recovery), @core.encode_doc(adopted)],
    deletes,
  )
}

///|
pub impl @core.StorageDriver for IndexedDbStorage with fn delete_doc(
  self,
  id,
  account,
) {
  let key = match account {
    Some(acc) => @core.replica_storage_key(acc, id)
    None => @core.local_storage_key(id)
  }
  self.mutate([], [], [key])
}
