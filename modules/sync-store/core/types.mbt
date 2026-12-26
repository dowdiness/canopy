///|
pub using @protocol {
  type BaseRevision,
  type InvalidValue,
  type AccountId,
  type Baseline,
  type ChangeTime,
  type DiscoveryPage,
  type DocumentId,
  type OperationId,
  type PendingContent,
  type PendingOp,
  type Receipt,
  type RemoteDocument,
  type RemoteEntry,
  type SavedRevision,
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
pub enum Session {
  Checking
  SignedOut
  SignedIn(AccountId, String)
  SigningOut(AccountId, String)
  SignOutFailed(AccountId, String)
  SessionUnavailable
}

///|
#derive(Eq, Debug)
pub enum CatalogStatus {
  Idle
  Loading
  Ready
  Unavailable
}

///|
/// Account-scoped part of a document. Absent for local-only documents.
#derive(Eq, Debug, ToJson, FromJson)
pub struct Replica {
  account : AccountId
  /// What this device and the cloud last agreed on.
  baseline : Baseline
  /// A change that this device decided to send and that has no answer yet.
  pending : PendingOp?
}

///|
/// What storage keeps of a document.
#derive(Eq, Debug)
pub struct StoredDoc {
  id : DocumentId
  text : String
  changed_at : ChangeTime
  deleting : Bool
  replica : Replica?
}

///|
pub fn StoredDoc::on_device(
  id : DocumentId,
  text : String,
  changed_at : ChangeTime,
) -> StoredDoc {
  { id, text, changed_at, deleting: false, replica: None, }
}

///|
pub fn StoredDoc::of_account(
  id : DocumentId,
  account : AccountId,
  text : String,
  changed_at : ChangeTime,
  baseline~ : Baseline = Missing,
  pending? : PendingOp,
  deleting~ : Bool = false,
) -> StoredDoc {
  {
    id,
    text,
    changed_at,
    deleting,
    replica: Some({ account, baseline, pending, }),
  }
}

///|
/// The write of a document that is under way. There is at most one.
#derive(Eq, Debug)
priv struct Writing {
  request : Int32
  /// `None` while the document is being removed.
  record : StoredDoc?
}

///|
/// A document as facts: what the person wants, what the device and the cloud
/// have, and why the next step has to wait. Everything else is computed from
/// them, see `document.mbt` and `next_step.mbt`.
#derive(Eq, Debug)
pub struct Doc {
  id : DocumentId
  text : String
  changed_at : ChangeTime
  priv deleting : Bool
  priv replica : Replica?
  /// The record that is on this device for certain.
  priv stored : StoredDoc?
  priv writing : Writing?
  /// A version of the cloud, or its deletion, that the person has not accepted.
  priv newer : RemoteDocument?
  priv refused_text : String?
  /// The autosave after the last edit has not started yet.
  priv typing : Bool
  priv edit_seq : Int32
  priv write_failed : Bool
  priv offline : Bool
  /// A change or a read of this document is on its way.
  priv requesting : Bool
  /// The cloud has a revision that is not known here.
  priv must_read : Bool
}

///|
#derive(Eq, Debug)
pub enum SaveState {
  Saved
  Dirty
  Saving
  SaveFailed
}

///|
/// Reason why synchronization is paused without retrying.
#derive(Eq, Debug)
pub enum PauseReason {
  DocumentTooLarge
  RevisionLimitReached
}

///|
/// How far a document of an account is synchronized.
#derive(Eq, Debug)
pub enum SyncPhase {
  Ready
  /// The cloud does not have the latest change yet.
  Sending
  /// The last attempt to reach the cloud got no answer.
  RetryWait
  /// The change cannot be sent (HTTP 413 or the highest revision).
  Paused(PauseReason)
  /// The cloud has a newer version, and nothing changed here.
  UpdateAvailable(RemoteDocument)
  /// The cloud has a newer version, and the text changed here too.
  Diverged(RemoteDocument)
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
/// Self-contained I/O instruction emitted by the pure state machine.
/// Drivers can execute every variant without inspecting `Workspace`.
#derive(Eq, Debug)
pub(all) enum IoEffect {
  SaveDoc(Int32, StoredDoc)
  CommitFork(Int32, StoredDoc, StoredDoc)
  DeleteDoc(Int32, DocumentId, AccountId?)
  ResolveAccount
  SignOut
  Discover(AccountId)
  FetchRemote(AccountId, DocumentId, Int32?)
  Deliver(AccountId, DocumentId, PendingOp)
  ScheduleAutosave(DocumentId, Int32)
}

///|
/// UI-facing domain event emitted by the pure state machine.
#derive(Eq, Debug)
pub enum Event {
  Opened(Result[Unit, OpenFailure])
  Forked(DocumentId, DocumentId)
  RemoteOpened(DocumentId)
  DeleteSaveFailed(DocumentId)
  DeleteCompleted(DocumentId, Bool)
  LogoutCompleted(Bool)
}

///|
/// Completed I/O or timer result fed back into the pure state machine.
#derive(Eq, Debug)
pub(all) enum Response {
  Opened(Result[Array[StoredDoc], OpenFailure])
  DocSaved(Int32, DocumentId, Bool)
  ForkCommitted(Int32, DocumentId, DocumentId, Bool)
  DocDeleted(Int32, DocumentId, Bool)
  AutosaveElapsed(DocumentId, Int32)
  AccountResolved(AccountResult)
  LogoutCompleted(Bool)
  DiscoveryCompleted(AccountId, DiscoveryResult)
  RemoteFetched(AccountId, DocumentId, RemoteResult, Int32?)
  DeliveryCompleted(AccountId, DocumentId, OperationId, DeliveryResult)
}

///|
/// Result of a pure Workspace state transition, separating driver I/O from app events.
#derive(Eq, Debug)
pub(all) struct Transition {
  workspace : Workspace
  io : Array[IoEffect]
  events : Array[Event]
}

///|
pub fn Transition::pure(workspace : Workspace) -> Transition {
  { workspace, io: [], events: [], }
}

///|
pub fn Transition::of(
  workspace : Workspace,
  io~ : Array[IoEffect] = [],
  events~ : Array[Event] = [],
) -> Transition {
  { workspace, io, events, }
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
/// Makes illegal combinations of fetching, committing to local storage, and failure unrepresentable.
#derive(Eq, Debug)
pub enum RemoteOpen {
  Idle
  Fetching(DocumentId)
  /// The document joins the workspace once this record is stored.
  Committing(StoredDoc, Int32)
  Failed(DocumentId)
}

///|
/// Pure ID generator injected into Workspace transitions so core has zero FFI
/// or ambient global state.
pub(all) struct IdGen {
  document_id : () -> DocumentId
  operation_id : () -> OperationId
}
