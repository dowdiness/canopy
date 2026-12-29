///|
/// Keeps every document under its ID in one object store, and tells the other
/// tabs of the same browser what it changed.
struct IndexedDbStorage {
  db_name : String
  channel : Channel
}

///|
pub fn IndexedDbStorage::IndexedDbStorage(
  db_name~ : String,
) -> IndexedDbStorage {
  { db_name, channel: Channel::open(db_name), }
}

///|
/// Reaches every other tab that has the same database.
#external
priv type Channel

///|
extern "js" fn Channel::open(name : String) -> Channel =
  #| name => new BroadcastChannel(`${name}/documents`)

///|
extern "js" fn Channel::tell(channel : Channel, key : String) -> Unit =
  #| (channel, key) => channel.postMessage(key)

///|
/// The function gets the keys that the other tabs tell. The answer ends it.
extern "js" fn Channel::listen(
  channel : Channel,
  heard : (String) -> Unit,
) -> () -> Unit =
  #| (channel, heard) => {
  #|   const listener = event => { if (typeof event.data === "string") heard(event.data); };
  #|   channel.addEventListener("message", listener);
  #|   return () => channel.removeEventListener("message", listener);
  #| }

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
/// What a write found under its key, and whether that was what it expected.
#external
priv type Outcome

///|
extern "js" fn Outcome::is_expected(outcome : Outcome) -> Bool =
  #| outcome => outcome.expected

///|
/// Nothing, or the one entry.
extern "js" fn Outcome::found(outcome : Outcome) -> FixedArray[Entry] =
  #| outcome => outcome.found

///|
/// Look what is under the key, and only if `is_expected` says so of it, put
/// the record there, or remove what is there if there is no record, in the same
/// transaction. `nothing_expected` answers for an empty key. Without `changes`
/// it only looks. What is there and is no record moves to a key of its own first.
extern "js" fn Database::write(
  db : Database,
  key : String,
  record : String?,
  changes : Bool,
  nothing_expected : Bool,
  is_expected : (Entry) -> Bool,
  is_record : (Entry) -> Bool,
) -> @js_async.Promise[Outcome] =
  #| (db, key, record, changes, nothing_expected, is_expected, is_record) => new Promise((resolve, reject) => {
  #|   const writing = db.transaction("documents", "readwrite");
  #|   let outcome;
  #|   writing.oncomplete = () => resolve(outcome);
  #|   writing.onabort = () => reject(writing.error);
  #|   const store = writing.objectStore("documents");
  #|   const reading = store.get(key);
  #|   reading.onsuccess = () => {
  #|     const value = reading.result;
  #|     const found = value === undefined ? [] : [[key, value]];
  #|     const expected = value === undefined ? nothing_expected : is_expected(found[0]);
  #|     outcome = { expected, found };
  #|     if (!expected || !changes) return;
  #|     if (value !== undefined && !is_record(found[0]))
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
  expected~,
  record~,
) {
  let changes = record != expected
  let outcome = open_database(self.db_name)
    .wait()
    .write(
      id.value(),
      record.map(@core.Record::encode),
      changes,
      expected is None,
      entry => entry.record() == expected,
      entry => entry.record() is Some(_),
    )
    .wait() catch {
      _ => return Failed
    }
  guard outcome.is_expected() else {
    return Found(outcome.found().get(0).bind(Entry::record))
  }
  if changes {
    self.channel.tell(id.value())
  }
  Done
}

///|
pub impl @core.StorageDriver for IndexedDbStorage with fn watch(self, changed) {
  self.channel.listen(key => {
    let id = Some(@protocol.DocumentId::parse(key)) catch { _ => None }
    if id is Some(id) {
      changed(id)
    }
  })
}
