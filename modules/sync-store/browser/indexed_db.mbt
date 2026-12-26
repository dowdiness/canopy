///|
/// Keeps every document under its ID in one object store.
pub struct IndexedDbStorage {
  priv db_name : String
}

///|
pub fn IndexedDbStorage::IndexedDbStorage(
  db_name~ : String,
) -> IndexedDbStorage {
  { db_name, }
}

///|
#external
priv type Database

///|
/// Version 4 keeps a record under its ID. Before, the key also told the account,
/// if any, and the JSON was another one.
extern "js" fn open_database(
  name : String,
  upgrade_record : (String) -> String,
) -> @js_async.Promise[Database] =
  #| (name, upgradeRecord) => new Promise((resolve, reject) => {
  #|   const opening = indexedDB.open(name, 4);
  #|   opening.onupgradeneeded = () => {
  #|     const db = opening.result;
  #|     if (!db.objectStoreNames.contains("documents")) {
  #|       db.createObjectStore("documents");
  #|       return;
  #|     }
  #|     const store = opening.transaction.objectStore("documents");
  #|     const keys = store.getAllKeys();
  #|     const values = store.getAll();
  #|     values.onsuccess = () => {
  #|       const taken = new Set();
  #|       keys.result.forEach((key, at) => {
  #|         const record = upgradeRecord(values.result[at]);
  #|         const id = record && JSON.parse(record).id;
  #|         // What cannot be taken over is no reason to delete it.
  #|         if (!id || taken.has(id)) return;
  #|         taken.add(id);
  #|         store.put(record, id);
  #|         store.delete(key);
  #|       });
  #|     };
  #|   };
  #|   opening.onerror = () => reject(opening.error);
  #|   opening.onsuccess = () => {
  #|     const db = opening.result;
  #|     db.onversionchange = () => db.close();
  #|     resolve(db);
  #|   };
  #| })

///|
/// A record of database version 3 in the form of today. It may still be invalid.
extern "js" fn upgrade_record(value : String) -> String =
  #| value => {
  #|   try {
  #|     const [kind, { id, text, changed_at, deleting = false, replica }] = JSON.parse(value);
  #|     if (kind !== "Local" && kind !== "Synced") return "";
  #|     if (replica?.pending) {
  #|       const { id, base_revision: base, content } = replica.pending;
  #|       const change = content === "Delete" ? ["Delete", base]
  #|         : base === 0 ? ["Create", content[1], content[2], {}]
  #|         : ["Save", base, content[1], content[2]];
  #|       replica.pending = { id, change };
  #|     }
  #|     return JSON.stringify({ id, text, changed_at, deleting, replica });
  #|   } catch {
  #|     return "";
  #|   }
  #| }

///|
fn upgraded(value : String) -> String {
  @core.Record::decode(upgrade_record(value)).map_or("", @core.Record::encode)
}

///|
extern "js" fn Database::read_all(
  db : Database,
) -> @js_async.Promise[FixedArray[String]] =
  #| db => new Promise((resolve, reject) => {
  #|   const reading = db.transaction("documents").objectStore("documents").getAll();
  #|   // An earlier version may have left something else.
  #|   reading.onsuccess = () => resolve(reading.result.filter(value => typeof value === "string"));
  #|   reading.onerror = () => reject(reading.error);
  #| }).finally(() => db.close())

///|
/// Without a record, what is stored under the key is removed.
extern "js" fn Database::write(
  db : Database,
  key : String,
  record : String?,
) -> @js_async.Promise[Unit] =
  #| (db, key, record) => new Promise((resolve, reject) => {
  #|   const writing = db.transaction("documents", "readwrite");
  #|   writing.oncomplete = () => resolve();
  #|   writing.onabort = () => reject(writing.error);
  #|   const store = writing.objectStore("documents");
  #|   if (record === undefined) store.delete(key); else store.put(record, key);
  #| }).finally(() => db.close())

///|
pub impl @core.StorageDriver for IndexedDbStorage with fn open(self) {
  let stored = open_database(self.db_name, upgraded).wait().read_all().wait() catch {
      _ => return Err(StorageUnavailable)
    }
  Ok(stored.iter().filter_map(@core.Record::decode).collect())
}

///|
pub impl @core.StorageDriver for IndexedDbStorage with fn write(
  self,
  id,
  record,
) {
  open_database(self.db_name, upgraded)
  .wait()
  .write(id.value(), record.map(@core.Record::encode))
  .wait() catch {
    _ => return false
  }
  true
}
