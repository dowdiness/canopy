///|
pub struct IndexedDbStorage {
  db_name : String
  db_version : Int32
  store_name : String
  editing_hint_key : String
}

///|
pub fn IndexedDbStorage::new(
  db_name~ : String,
  db_version~ : Int32 = 3,
  store_name~ : String = "documents",
  editing_hint_key~ : String = "editing-document",
) -> IndexedDbStorage {
  { db_name, db_version, store_name, editing_hint_key, }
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
pub impl @core.StorageDriver for IndexedDbStorage with fn open(self) {
  let entries : Array[(String, String)] = []
  let ok = ffi_idb_load_all(self.db_name, self.db_version, self.store_name, (
    key,
    value,
  ) => entries.push((key, value))).wait() catch {
    _ => return Err(@core.OpenFailure::StorageUnavailable)
  }
  guard ok else { return Err(@core.OpenFailure::StorageUnavailable) }
  let docs : Array[@core.Doc] = []
  let mut editing_hint : @protocol.DocumentId? = None
  for entry in entries {
    let (k, v) = entry
    if k == self.editing_hint_key {
      editing_hint = Some(@protocol.DocumentId::parse(v)) catch { _ => None }
    } else if @core.decode_storage_entry(k, v) is Some(doc) {
      docs.push(doc)
    }
  }
  Ok({ docs, editing_hint, })
}

///|
pub impl @core.StorageDriver for IndexedDbStorage with fn save_doc(self, doc) {
  let key = @core.doc_storage_key(doc)
  let (has_delete_also, delete_also) = match doc.replica {
    Some(_) => (true, @core.local_storage_key(doc.id))
    None => (false, "")
  }
  ffi_idb_write(
    self.db_name,
    self.db_version,
    self.store_name,
    key,
    true,
    @core.encode_doc(doc),
    has_delete_also,
    delete_also,
  ).wait() catch {
    _ => false
  }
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
  ffi_idb_write(
    self.db_name,
    self.db_version,
    self.store_name,
    key,
    false,
    "",
    false,
    "",
  ).wait() catch {
    _ => false
  }
}

///|
pub impl @core.StorageDriver for IndexedDbStorage with fn save_editing_hint(
  self,
  id,
) {
  let _ = ffi_idb_write(
    self.db_name,
    self.db_version,
    self.store_name,
    self.editing_hint_key,
    true,
    id.value(),
    false,
    "",
  ).wait() catch {
    _ => false
  }
}
