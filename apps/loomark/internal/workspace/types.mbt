///|
fn valid_uuid(value : String) -> Bool {
  guard value.length() == 36 else { return false }
  for i in 0..<36 {
    if i == 8 || i == 13 || i == 18 || i == 23 {
      guard value[i] == '-' else { return false }
    } else {
      guard value[i] is ('0'..<='9' | 'a'..<='f' | 'A'..<='F') else {
        return false
      }
    }
  }
  value[14] is ('1'..<='8') && value[19] is ('8' | '9' | 'a' | 'b' | 'A' | 'B')
}

///|
extern "js" fn ffi_random_uuid() -> String =
  #| () => {
  #|   if (typeof globalThis.crypto?.randomUUID === "function") return globalThis.crypto.randomUUID();
  #|   return "xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx".replace(/[xy]/g, c => {
  #|     const r = (Math.random() * 16) | 0;
  #|     return (c === "x" ? r : (r & 0x3) | 0x8).toString(16);
  #|   });
  #| }

///|
extern "js" fn ffi_try_random_uuid() -> String =
  #| () => {
  #|   try {
  #|     if (typeof globalThis.crypto?.randomUUID === "function") {
  #|       return globalThis.crypto.randomUUID();
  #|     }
  #|     return "";
  #|   } catch {
  #|     return "";
  #|   }
  #| }

///|
extern "js" fn ffi_now_ms() -> Double =
  #| () => Date.now()

///|
pub(all) suberror InvalidValue {
  InvalidDocumentId
  InvalidAccountId
  InvalidOperationId
  InvalidRevision
  InvalidChangeTime
}

///|
#derive(Eq, Hash, Debug)
pub struct DocumentId(String)

///|
pub fn DocumentId::parse(value : String) -> DocumentId raise InvalidValue {
  guard valid_uuid(value) else { raise InvalidDocumentId }
  DocumentId(value.to_lower())
}

///|
pub fn DocumentId::generate() -> DocumentId {
  DocumentId(ffi_random_uuid().to_lower())
}

///|
pub fn DocumentId::try_generate() -> DocumentId? {
  let raw = ffi_try_random_uuid()
  guard !raw.is_empty() else { return None }
  Some(DocumentId::parse(raw)) catch {
    _ => None
  }
}

///|
pub fn DocumentId::value(self : Self) -> String {
  self.0
}

///|
pub impl Show for DocumentId with fn output(self, logger) {
  logger.write_string(self.0)
}

///|
pub impl Compare for DocumentId with fn compare(self, other) {
  self.0.lexical_compare(other.0)
}

///|
pub impl ToJson for DocumentId with fn to_json(self) {
  ToJson::to_json(self.0)
}

///|
pub impl @json.FromJson for DocumentId with fn from_json(json, path) {
  let raw : String = @json.from_json(json, path~)
  DocumentId::parse(raw) catch {
    _ => raise @json.JsonDecodeError((path, "invalid document id"))
  }
}

///|
#derive(Eq, Hash, Debug)
pub struct AccountId(String)

///|
pub fn AccountId::parse(value : String) -> AccountId raise InvalidValue {
  guard !value.is_empty() && value.length() <= 256 else {
    raise InvalidAccountId
  }
  AccountId(value)
}

///|
pub fn AccountId::value(self : Self) -> String {
  self.0
}

///|
pub impl Compare for AccountId with fn compare(self, other) {
  self.0.lexical_compare(other.0)
}

///|
pub impl ToJson for AccountId with fn to_json(self) {
  ToJson::to_json(self.0)
}

///|
pub impl @json.FromJson for AccountId with fn from_json(json, path) {
  let raw : String = @json.from_json(json, path~)
  AccountId::parse(raw) catch {
    _ => raise @json.JsonDecodeError((path, "invalid account id"))
  }
}

///|
#derive(Eq, Hash, Debug)
pub struct OperationId(String)

///|
pub fn OperationId::parse(value : String) -> OperationId raise InvalidValue {
  guard valid_uuid(value) else { raise InvalidOperationId }
  OperationId(value.to_lower())
}

///|
pub fn OperationId::generate() -> OperationId {
  OperationId(ffi_random_uuid().to_lower())
}

///|
pub fn OperationId::value(self : Self) -> String {
  self.0
}

///|
pub impl ToJson for OperationId with fn to_json(self) {
  ToJson::to_json(self.0)
}

///|
pub impl @json.FromJson for OperationId with fn from_json(json, path) {
  let raw : String = @json.from_json(json, path~)
  OperationId::parse(raw) catch {
    _ => raise @json.JsonDecodeError((path, "invalid OperationId"))
  }
}

///|
#derive(Eq, Compare, Debug)
pub struct ChangeTime(Double)

///|
pub fn ChangeTime::now() -> ChangeTime {
  ChangeTime(ffi_now_ms())
}

///|
pub fn ChangeTime::parse(value : Double) -> ChangeTime raise InvalidValue {
  guard value >= 0.0 &&
    value <= 9007199254740991.0 &&
    @double.floor(value) == value else {
    raise InvalidChangeTime
  }
  ChangeTime(value)
}

///|
pub fn ChangeTime::value(self : Self) -> Double {
  self.0
}

///|
pub impl ToJson for ChangeTime with fn to_json(self) {
  ToJson::to_json(self.0)
}

///|
pub impl @json.FromJson for ChangeTime with fn from_json(json, path) {
  let raw : Double = @json.from_json(json, path~)
  ChangeTime::parse(raw) catch {
    _ => raise @json.JsonDecodeError((path, "invalid change time"))
  }
}

///|
#derive(Eq, Compare, Debug)
pub struct SavedRevision(Double)

///|
pub fn SavedRevision::parse(value : Double) -> SavedRevision raise InvalidValue {
  guard value >= 1.0 &&
    value <= 9007199254740991.0 &&
    @double.floor(value) == value else {
    raise InvalidRevision
  }
  SavedRevision(value)
}

///|
pub fn SavedRevision::value(self : Self) -> Double {
  self.0
}

///|
pub impl ToJson for SavedRevision with fn to_json(self) {
  ToJson::to_json(self.0)
}

///|
pub impl @json.FromJson for SavedRevision with fn from_json(json, path) {
  let raw : Double = @json.from_json(json, path~)
  SavedRevision::parse(raw) catch {
    _ => raise @json.JsonDecodeError((path, "invalid saved revision"))
  }
}

///|
/// Ordering key for document lists: newest changed_at first, then DocumentId ascending.
#derive(Eq, Debug)
pub struct IndexKey(ChangeTime, DocumentId)

///|
pub impl Compare for IndexKey with fn compare(self, other) {
  let by_time = Compare::compare(other.0, self.0)
  if by_time != 0 {
    by_time
  } else {
    Compare::compare(self.1, other.1)
  }
}

///|
#derive(Eq, Debug, ToJson, @json.FromJson)
pub(all) enum RemoteDocument {
  Missing
  Present(SavedRevision, String, ChangeTime)
  Deleted(SavedRevision)
}

///|
#derive(Eq, Debug)
pub(all) enum RemoteEntry {
  Present(DocumentId, SavedRevision, String, ChangeTime)
  Deleted(DocumentId, SavedRevision)
}

///|
pub fn RemoteEntry::document_id(self : Self) -> DocumentId {
  match self {
    Present(id, _, _, _) | Deleted(id, _) => id
  }
}

///|
pub fn RemoteEntry::revision(self : Self) -> SavedRevision {
  match self {
    Present(_, rev, _, _) | Deleted(_, rev) => rev
  }
}

///|
#derive(Eq, Debug, ToJson, @json.FromJson)
pub(all) enum PendingContent {
  Save(String, ChangeTime)
  Delete
}

///|
#derive(Eq, Debug, ToJson, @json.FromJson)
pub(all) struct PendingOp {
  id : OperationId
  base_revision : Double
  content : PendingContent
}

///|
#derive(Eq, Debug)
pub(all) enum AccountResult {
  SignedOut
  Resolved(AccountId, String)
  AccountUnavailable
}

///|
#derive(Eq, Debug)
pub(all) enum DeliveryResult {
  Acknowledged(SavedRevision)
  RevisionConflict
  AccountChanged
  DocumentTooLarge
  OperationRejected
  Unavailable
}

///|
#derive(Eq, Debug)
pub(all) enum RemoteResult {
  Found(RemoteDocument)
  AccountChanged
  Unavailable
}

///|
#derive(Eq, Debug)
pub(all) enum DiscoveryResult {
  Discovered(Array[RemoteEntry])
  AccountChanged
  Unavailable
}

///|
#derive(Eq, Debug)
pub(all) enum Session {
  Checking
  SignedOut
  SignedIn(AccountId, String)
  SigningOut(AccountId, String)
  SignOutFailed(AccountId, String)
  SessionUnavailable
}

///|
#derive(Eq, Debug)
pub(all) enum CatalogStatus {
  Idle
  Loading
  Ready
  Unavailable
}

///|
#derive(Eq, Debug)
pub(all) enum SaveState {
  Saved
  Dirty
  Saving(Int32)
  SaveFailed
}

///|
/// Last server-acknowledged document state.
#derive(Eq, Debug)
pub(all) enum Baseline {
  Missing
  Present(SavedRevision, String, ChangeTime)
}

///|
pub fn Baseline::revision(self : Self) -> SavedRevision? {
  match self {
    Missing => None
    Present(rev, _, _) => Some(rev)
  }
}

///|
pub fn Baseline::text(self : Self) -> String? {
  match self {
    Missing => None
    Present(_, text, _) => Some(text)
  }
}

///|
/// Current synchronization phase for an account-linked replica.
#derive(Eq, Debug)
pub(all) enum SyncPhase {
  Ready
  /// Operation being persisted to IndexedDB (WAL) before network delivery starts.
  Staging(PendingOp)
  /// Durable operation written to IndexedDB and currently in flight over the network.
  Sending(PendingOp)
  /// Retryable failure or recovered durable operation after browser restart.
  RetryWait(PendingOp?)
  /// Non-retryable failure (e.g. HTTP 413 DocumentTooLarge) until text changes.
  PausedTooLarge
  /// Remote has a newer version while local text matches baseline.
  UpdateAvailable(RemoteDocument)
  /// Both local text and remote revision changed independently.
  Diverged(RemoteDocument)
}

///|
/// Account-scoped synchronization state. Absent for local-only Source documents.
#derive(Eq, Debug)
pub(all) struct Replica {
  account : AccountId
  baseline : Baseline
  phase : SyncPhase
}

///|
/// Exclusive lifecycle state of a document in the local workspace.
#derive(Eq, Debug)
pub(all) enum DocLifecycle {
  /// Newly created empty document not yet persisted to IndexedDB.
  Draft
  /// Normal persisted (or dirty) document visible to the user.
  Live
  /// Local deletion or replica tombstone write in flight; shown disabled until storage confirms.
  DeletingLocal
  /// Durable synchronized deletion awaiting server DELETE acknowledgement; hidden from lists.
  Tombstone
}

///|
/// Unified document record with illegal state combinations unrepresentable.
#derive(Eq, Debug)
pub struct Doc {
  id : DocumentId
  text : String
  saved_text : String?
  changed_at : ChangeTime
  replica : Replica?
  save : SaveState
  lifecycle : DocLifecycle
  edit_seq : Int32
}

///|
pub fn Doc::name(self : Self) -> String {
  @document_lead.derive_name(self.text)
}

///|
pub fn Doc::account(self : Self) -> AccountId? {
  self.replica.map(r => r.account)
}

///|
pub fn Doc::sync_phase(self : Self) -> SyncPhase? {
  self.replica.map(r => r.phase)
}

///|
pub fn Doc::baseline(self : Self) -> Baseline {
  match self.replica {
    Some(r) => r.baseline
    None => Missing
  }
}

///|
pub fn Doc::is_draft(self : Self) -> Bool {
  self.lifecycle is Draft
}

///|
pub fn Doc::is_deleting(self : Self) -> Bool {
  self.lifecycle is (DeletingLocal | Tombstone)
}

///|
pub fn Doc::is_tombstone(self : Self) -> Bool {
  self.lifecycle is Tombstone
}

///|
#derive(Eq, Debug)
pub(all) enum LocalDurability {
  Durable
  Saving
  Failed
}

///|
#derive(Eq, Debug)
pub(all) enum OpenFailure {
  StorageUnavailable
}

///|
#derive(Eq, Debug)
pub(all) struct StoredWorkspace {
  docs : Array[Doc]
  editing_hint : DocumentId?
}

///|
#derive(Eq, Debug)
pub(all) enum Effect {
  SaveDoc(Int32, Doc)
  DeleteDoc(Int32, DocumentId)
  SaveEditingHint(DocumentId)
  ResolveAccount
  SignOut
  Discover(AccountId)
  FetchRemote(AccountId, DocumentId)
  Deliver(AccountId, DocumentId, PendingOp)
  ScheduleAutosave(DocumentId)
  Forked(DocumentId, DocumentId)
  RemoteOpened(DocumentId)
  DeleteSaveFailed(DocumentId)
}

///|
#derive(Eq, Debug)
pub struct ListedDoc {
  id : DocumentId
  text : String
  changed_at : ChangeTime
  remote_only : Bool
  deleting : Bool
  save_failed : Bool
  sync_failed : Bool
  update_available : Bool
  diverged : Bool
}

///|
/// Lifecycle state for opening a remote-only document.
/// Makes illegal combinations of fetching, committing to IndexedDB, and failure unrepresentable.
#derive(Eq, Debug)
pub(all) enum RemoteOpen {
  Idle
  Fetching(DocumentId)
  Committing(DocumentId, Int32)
  Failed(DocumentId)
}
