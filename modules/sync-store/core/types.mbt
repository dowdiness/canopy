///|
pub using @protocol {
  type BaseRevision,
  type InvalidValue,
  type AccountId,
  type Baseline,
  type ChangeTime,
  type DiscoveryPage,
  type DocumentId,
  type Change,
  type Operation,
  type OperationId,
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
  /// The document may be another one than the change was made for.
  Refused
  AccountChanged
  DocumentTooLarge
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
  /// With the number of the question who is signed in, once it is asked. Only
  /// its answer counts.
  Checking(Int32?)
  SignedOut
  /// The account may be checked again meanwhile.
  SignedIn(AccountId, String, check~ : Int32?)
  SigningOut(AccountId, String)
  SignOutFailed(AccountId, String)
  SessionUnavailable
}

///|
#derive(Eq, Debug)
pub enum CatalogStatus {
  Idle
  /// With the number of the request. Only its answer counts.
  Loading(Int32)
  Ready
  Unavailable
}

///|
/// Account-scoped part of a document. Absent for local-only documents.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct Replica {
  account : AccountId
  /// What this device and the cloud last agreed on.
  baseline : Baseline
  /// A change that this device decided to send and that has no answer yet.
  pending : Operation?
}

///|
/// A document as the person or the device has it, and what storage keeps of it.
/// Its JSON cannot change, or documents that are already stored no longer decode.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct Record {
  id : DocumentId
  text : String
  changed_at : ChangeTime
  deleting : Bool
  replica : Replica?
}

///|
/// The newest that is known of a document in the cloud.
#derive(Eq, Debug)
priv enum Cloud {
  /// Not known, but for a document that is here not the baseline.
  Unknown
  /// The list shows only the beginning of the text.
  Listed(SavedRevision, String, ChangeTime)
  Read(RemoteDocument)
}

///|
#derive(Eq, Debug)
priv enum Progress[T] {
  Idle
  Running(T)
  Failed(T)
}

///|
/// A document that is known, also if only the cloud has it: three copies, and what
/// is being done to make them equal. Everything else is computed by comparing
/// them, see `document.mbt` and `next_step.mbt`.
#derive(Eq, Debug)
pub struct Doc {
  id : DocumentId
  /// As the person has it. `None` if only the cloud has it.
  priv wanted : Record?
  /// What is on this device for certain.
  priv stored : Record?
  priv cloud : Cloud
  /// The one write under way, or the one that failed; `None` in it removes.
  priv writing : Progress[Record?]
  /// The one request under way, or the one that failed, by its number.
  priv asking : Progress[Int32]
  priv refused_text : String?
  /// The timer of the last edit, by its number, until it elapses.
  priv typing : Int32?
  /// The document that got the text which was here. As long as it was never
  /// stored, the record of this one is all that keeps that text.
  priv waits_for : DocumentId?
}

///|
#derive(Eq, Debug)
pub(all) enum SaveState {
  Saved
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
  /// The cloud has a newer text, and nothing changed here.
  UpdateAvailable
  /// The cloud does not have the document any more.
  DeletedInCloud(edited~ : Bool)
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
  /// Without a record, what is stored of the document is removed.
  Write(DocumentId, Record?)
  ResolveAccount(Int32)
  SignOut
  Discover(AccountId, Int32)
  Read(AccountId, DocumentId, Int32)
  Send(AccountId, DocumentId, Operation, Int32)
  ScheduleAutosave(DocumentId, Int32)
}

///|
/// UI-facing domain event emitted by the pure state machine.
#derive(Eq, Debug)
pub enum Event {
  Opened(Result[Unit, OpenFailure])
  Forked(DocumentId, DocumentId)
  /// A deletion that was asked for here took the document from the list.
  Deleted(DocumentId)
  /// The deletion could not be stored, so the document stays.
  NotRemoved(DocumentId)
  LogoutCompleted(Bool)
}

///|
/// Completed I/O or timer result fed back into the pure state machine.
#derive(Eq, Debug)
pub(all) enum Response {
  Opened(Result[Array[Record], OpenFailure])
  Written(DocumentId, Bool)
  AutosaveElapsed(DocumentId, Int32)
  AccountResolved(Int32, AccountResult)
  LogoutCompleted(Bool)
  DiscoveryCompleted(Int32, DiscoveryResult)
  ReadCompleted(DocumentId, Int32, RemoteResult)
  SendCompleted(DocumentId, Int32, DeliveryResult)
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
/// Do both, one after the other.
fn Transition::and_then(
  self : Transition,
  next : (Workspace) -> Transition,
) -> Transition {
  let { workspace, io, events, } = next(self.workspace)
  { workspace, io: [..self.io, ..io], events: [..self.events, ..events], }
}

///|
fn Transition::pure(workspace : Workspace) -> Transition {
  { workspace, io: [], events: [], }
}

///|
fn Transition::of(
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
  saved : Bool
}

///|
/// How far the text of a document is that only the cloud has.
#derive(Eq, Debug)
pub enum DownloadState {
  NotStarted
  Downloading
  DownloadFailed
}

///|
/// Pure ID generator injected into Workspace transitions so core has zero FFI
/// or ambient global state.
pub(all) struct IdGen {
  document_id : () -> DocumentId
  operation_id : () -> OperationId
}
