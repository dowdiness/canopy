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
/// A browser that still has the documents of an earlier version keeps them, and
/// does not open.
extern "js" fn open_database(name : String) -> @js_async.Promise[Database] =
  #| name => new Promise((resolve, reject) => {
  #|   const opening = indexedDB.open(name, 4);
  #|   opening.onupgradeneeded = ({ oldVersion }) => {
  #|     if (oldVersion === 0) opening.result.createObjectStore("documents");
  #|     else opening.transaction.abort();
  #|   };
  #|   opening.onerror = () => reject(opening.error);
  #|   opening.onsuccess = () => {
  #|     const db = opening.result;
  #|     db.onversionchange = () => db.close();
  #|     resolve(db);
  #|   };
  #| })

///|
/// What is not a text becomes one that does not decode.
extern "js" fn Database::read_all(
  db : Database,
) -> @js_async.Promise[FixedArray[String]] =
  #| db => new Promise((resolve, reject) => {
  #|   const reading = db.transaction("documents").objectStore("documents").getAll();
  #|   reading.onsuccess = () => resolve(reading.result.map(String));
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
  let stored = open_database(self.db_name).wait().read_all().wait() catch {
      _ => return Err(StorageUnavailable)
    }
  Ok([ for raw in stored => @core.Record::decode(raw) ]) catch {
    _ => Err(UnreadableDocument)
  }
}

///|
pub impl @core.StorageDriver for IndexedDbStorage with fn write(
  self,
  id,
  record,
) {
  open_database(self.db_name)
  .wait()
  .write(id.value(), record.map(@core.Record::encode))
  .wait() catch {
    _ => return false
  }
  true
}
