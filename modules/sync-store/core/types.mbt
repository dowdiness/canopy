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
/// Reason why synchronization is paused without retrying.
#derive(Eq, Debug)
pub(all) enum PauseReason {
  DocumentTooLarge
  RevisionLimitReached
}

///|
/// Current synchronization phase for an account-linked replica.
#derive(Eq, Debug)
pub(all) enum SyncPhase {
  Ready
  /// Operation being persisted to local storage (WAL) before network delivery starts.
  Staging(PendingOp)
  /// Durable operation written to local storage and currently in flight over the network.
  Sending(PendingOp)
  /// Retryable failure or recovered durable operation after restart.
  RetryWait(PendingOp?)
  /// Non-retryable pause (e.g. HTTP 413 DocumentTooLarge or max revision reached).
  Paused(PauseReason)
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
  /// Newly created empty document not yet persisted to local storage.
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
/// Self-contained I/O instruction emitted by the pure state machine.
/// Drivers can execute every variant without inspecting `Workspace`.
#derive(Eq, Debug)
pub(all) enum IoEffect {
  SaveDoc(Int32, Doc)
  CommitFork(Int32, Doc, Doc)
  DeleteDoc(Int32, DocumentId, AccountId?)
  SaveEditingHint(DocumentId)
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
pub(all) enum Event {
  Opened(Result[StoredWorkspace, OpenFailure])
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
  Opened(Result[StoredWorkspace, OpenFailure])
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
pub(all) enum RemoteOpen {
  Idle
  Fetching(DocumentId)
  Committing(DocumentId, Int32)
  Failed(DocumentId)
}

///|
/// Pure ID generator injected into Workspace transitions so core has zero FFI
/// or ambient global state.
pub(all) struct IdGen {
  document_id : () -> DocumentId
  operation_id : () -> OperationId
}

///|
pub fn Doc::stored_local(
  id : DocumentId,
  text : String,
  changed_at : ChangeTime,
) -> Doc {
  {
    id,
    text,
    saved_text: Some(text),
    changed_at,
    replica: None,
    save: Saved,
    lifecycle: Live,
    edit_seq: 0,
  }
}

///|
pub fn Doc::stored_replica(
  id : DocumentId,
  account : AccountId,
  text : String,
  changed_at : ChangeTime,
  baseline~ : Baseline = Missing,
  phase~ : SyncPhase = Ready,
) -> Doc {
  {
    id,
    text,
    saved_text: Some(text),
    changed_at,
    replica: Some({ account, baseline, phase, }),
    save: Saved,
    lifecycle: Live,
    edit_seq: 0,
  }
}
