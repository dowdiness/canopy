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
/// What an earlier version stored stays, as unreadable.
extern "js" fn open_database(name : String) -> @js_async.Promise[Database] =
  #| name => new Promise((resolve, reject) => {
  #|   const opening = indexedDB.open(name, 4);
  #|   opening.onupgradeneeded = () => {
  #|     const db = opening.result;
  #|     if (!db.objectStoreNames.contains("documents")) db.createObjectStore("documents");
  #|   };
  #|   opening.onerror = () => reject(opening.error);
  #|   opening.onsuccess = () => {
  #|     const db = opening.result;
  #|     db.onversionchange = () => db.close();
  #|     resolve(db);
  #|   };
  #| })

///|
/// A key and what is stored under it.
#external
priv type Entry

///|
extern "js" fn Entry::key(entry : Entry) -> String = "([key]) => String(key)"

///|
/// Every version stored texts. For anything else, JSON or else its kind.
extern "js" fn Entry::text(entry : Entry) -> String =
  #| ([, value]) => {
  #|   if (typeof value === "string") return value;
  #|   try { return String(JSON.stringify(value)); }
  #|   catch { return Object.prototype.toString.call(value); }
  #| }

///|
extern "js" fn Database::read_all(
  db : Database,
) -> @js_async.Promise[FixedArray[Entry]] =
  #| db => new Promise((resolve, reject) => {
  #|   const reading = db.transaction("documents");
  #|   const store = reading.objectStore("documents");
  #|   const keys = store.getAllKeys();
  #|   const values = store.getAll();
  #|   reading.oncomplete = () => resolve(keys.result.map((key, i) => [key, values.result[i]]));
  #|   reading.onabort = () => reject(reading.error);
  #| }).finally(() => db.close())

///|
/// Without a record, what is stored under the key is removed. What is there and
/// is no record moves to a key of its own first.
extern "js" fn Database::write(
  db : Database,
  key : String,
  record : String?,
  is_record : (Entry) -> Bool,
) -> @js_async.Promise[Unit] =
  #| (db, key, record, is_record) => new Promise((resolve, reject) => {
  #|   const writing = db.transaction("documents", "readwrite");
  #|   writing.oncomplete = () => resolve();
  #|   writing.onabort = () => reject(writing.error);
  #|   const store = writing.objectStore("documents");
  #|   const reading = store.get(key);
  #|   reading.onsuccess = () => {
  #|     const value = reading.result;
  #|     if (value !== undefined && !is_record([key, value]))
  #|       store.add(value, `unreadable/${key}/${crypto.randomUUID()}`);
  #|     if (record === undefined) store.delete(key); else store.put(record, key);
  #|   };
  #| }).finally(() => db.close())

///|
/// The record in an entry, if there is one and the key is its ID.
fn Entry::record(self : Entry) -> @core.Record? {
  let record = @core.Record::decode(self.text()) catch { _ => return None }
  if record.id.value() == self.key() {
    Some(record)
  } else {
    None
  }
}

///|
pub impl @core.StorageDriver for IndexedDbStorage with fn open(self) {
  let entries = open_database(self.db_name).wait().read_all().wait() catch {
      _ => return None
    }
  let records = []
  let unreadable = Map([])
  for entry in entries {
    match entry.record() {
      Some(record) => records.push(record)
      None => unreadable[entry.key()] = entry.text()
    }
  }
  Some({ records, unreadable, })
}

///|
pub impl @core.StorageDriver for IndexedDbStorage with fn write(
  self,
  id,
  record,
) {
  open_database(self.db_name)
  .wait()
  .write(id.value(), record.map(@core.Record::encode), entry => {
    entry.record() is Some(_)
  })
  .wait() catch {
    _ => return false
  }
  true
}
