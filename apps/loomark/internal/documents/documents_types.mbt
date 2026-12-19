///|
using @source_repository {
  type AccountId,
  type ChangeTime,
  type DeleteFailure,
  type Document,
  type DocumentId,
  type DocumentReplica,
  type RemoteHead,
  type ReplicaFailure,
  type ReplicaWrite,
  type SaveFailure,
  type SavedDocuments,
}

///|
#derive(Eq, Hash, Debug)
pub enum Key {
  Source(DocumentId)
  Replica(AccountId, DocumentId)
}

///|
#derive(Eq)
priv enum LocalDocumentOrigin {
  EphemeralNew
  ImportedNew
  Existing
}

///|
#derive(Eq)
priv enum DocumentPersistence {
  Source(LocalDocumentOrigin, SourceLifecycle)
  StartingSync(AccountId, Document, Autosave)
  Replica(AccountId, ReplicaDeletePhase, Autosave)
  Forking(ForkOwnership, Autosave)
}

///|
#derive(Eq)
priv enum ReplicaDeletePhase {
  ReplicaAvailable
  ReplicaPending
  ReplicaFailed(ReplicaFailure)
}

///|
#derive(Eq)
priv struct ForkOwnership {
  account : AccountId
  original : DocumentId
  recovery : Document
}

///|
#derive(Eq)
priv struct DeletionFailure {
  operation : DeleteOperation
  cause : DeleteFailure
}

///|
#derive(Eq)
priv enum SourceLifecycle {
  Writable(SourceSave, DeletionFailure?)
  WaitingToDelete(SaveOperation, DeleteOperation, AutosaveWindow?)
  Deleting(DeleteOperation, Autosave)
}

///|
/// Only a writable Source can start a write. WaitingToDelete owns an already
/// running write; Deleting can retain autosave work but never a running write.
#derive(Eq)
priv enum SourceSave {
  Idle
  Waiting(AutosaveWindow)
  Saving(SaveOperation, AutosaveWindow?)
  Failed(SaveFailure)
}

///|
/// Autosave scheduling without a Source write. Idle means no scheduled work,
/// not a durability acknowledgment; Replica durability belongs to its lane.
#derive(Eq)
priv enum Autosave {
  Idle
  Waiting(AutosaveWindow)
  Failed(SaveFailure)
}

///|
#derive(Eq)
priv enum AutosaveEligibility {
  Deferred
  Eligible
}

///|
#derive(Eq)
priv struct AutosaveWindow {
  maximum_id : Int32
  maximum_armed : Bool
  eligibility : AutosaveEligibility
}

///|
#derive(Eq)
priv enum LeadSource {
  Unlisted
  Available(String)
}

///|
#derive(Eq)
priv enum Editing {
  Idle
  Waiting(Int32)
  ComposingIdle
  ComposingWaiting(Int32)
  ComposingReady
}

///|
#derive(Eq)
priv struct Record {
  persistence : DocumentPersistence
  document : Document
  version : Int32
  edit : Editing
  lead_source : LeadSource
}

///|
#derive(Eq)
pub struct SaveOperation {
  key : Key
  document : Document
  priv request_id : Int32
}

///|
#derive(Eq)
pub struct DeleteOperation {
  key : Key
  document_id : DocumentId
  request_id : Int32
}

///|
#derive(Eq)
pub struct ReplicaEdit {
  priv durable : DocumentReplica
  priv document : Document
}

///|
pub enum Edit {
  Changed(Transition)
  SameText
}

///|
pub enum Delete {
  Accepted(Transition)
  AlreadyPending
}

///|
pub enum Update {
  Applied(Transition)
  // The current input is already satisfied; no transition is needed.
  Unchanged
  Superseded
}

///|
pub struct Transition {
  model : Model
  effects : ReadOnlyArray[Action]
}

///|
pub(all) enum Msg {
  Imported(DocumentId, String, ChangeTime)
  CompositionStarted(Key)
  CompositionEnded(Key)
  RetrySave(Key)
  VisibilityFlush(Key)
  VisibilityFlushAll
  ApplyPendingEdit(Key, Int32)
  DismissDeleteFailure(Key)
  MaximumElapsed(Int32)
  Saved(SaveOperation, Document)
  SaveFailed(SaveOperation, SaveFailure)
  Deleted(DeleteOperation, DocumentId)
  DeleteFailed(DeleteOperation, DeleteFailure)
  ReplicaAdvanced(ReplicaWrite)
  ReplicaSettled(ReplicaWrite, Key?)
  ReplicaDeletionFailed(ReplicaWrite, ReplicaFailure)
  Promoted(ReplicaWrite)
  PromotionFailed(ReplicaWrite, ReplicaFailure)
}

///|
pub fn Msg::from_replica_completion(
  active : ReplicaWrite,
  completion : @replica_persistence.Completion,
  mounted : Key?,
) -> Msg? {
  match completion {
    Current(write) =>
      Some(
        if active is ReplicaWrite::PromoteSource(_) {
          Promoted(write)
        } else {
          ReplicaSettled(write, mounted)
        },
      )
    Superseded(write, _) =>
      Some(
        if active is ReplicaWrite::PromoteSource(_) {
          Promoted(write)
        } else {
          ReplicaAdvanced(write)
        },
      )
    Retryable(_, _, _) => None
    Failed(write, failure) =>
      if active is ReplicaWrite::PromoteSource(_) {
        Some(PromotionFailed(write, failure))
      } else {
        Some(ReplicaDeletionFailed(write, failure))
      }
  }
}

///|
pub(all) enum Action {
  ArmMaximum(Int32)
  PersistSource(SaveOperation)
  StoreReplica(ReplicaWrite)
  SaveReplica(ReplicaEdit)
  DeleteReplica(ReplicaEdit)
  RetryReplica(AccountId, DocumentId)
  DeleteSource(DeleteOperation)
}

///|
#derive(Eq, Debug)
pub(all) suberror CreateError {
  DocumentAlreadyExists(Key)
}

///|
#derive(Eq, Debug)
pub(all) suberror EditError {
  DocumentMissing(Key)
  PendingDeletion(Key)
}

///|
#derive(Eq, Debug)
pub(all) suberror DeleteError {
  DocumentMissing(Key)
  OwnershipTransferInProgress(Key)
  ReplicaMissing(Key)
}

///|
#derive(Eq, Debug)
pub(all) suberror UpdateError {
  DocumentMissing(Key)
  PendingDeletion(Key)
  CompositionInProgress(Key)
  DocumentMismatch(Key)
  DocumentAlreadyExists(Key)
  InvalidAcknowledgment(Key)
}

///|
/// A document listed in the Document index.
pub struct ListedDocument {
  key : Key
  /// The text its lead is taken from, which lags typing by a short pause.
  source : String
  /// The index searches current text, excluding uncommitted IME composition.
  index_text : String
  save_status : SaveStatus
  delete_status : DeleteStatus
  index_key : @source_repository.IndexKey
}

///|
#derive(Eq)
pub(all) enum SaveStatus {
  Clean
  Unsaved
  SaveFailed(SaveFailure)
}

///|
#derive(Eq)
pub(all) enum DeleteStatus {
  NotDeletable
  Deletable
  DeletePending
  DeleteFailed(DeleteFailure)
  DeletePersistenceFailed(ReplicaFailure)
}

///|
#derive(Eq)
pub(all) enum SyncStart {
  Unavailable
  Ready(StartSync)
  Starting
}

///|
#derive(Eq)
pub struct StartSync {
  priv key : Key
  priv account : AccountId
  priv document : Document
}

///|
#derive(Eq)
pub struct AcceptRemote {
  priv key : Key
  priv version : Int32
  priv update : @source_repository.RemoteUpdate
}

///|
#derive(Eq)
pub(all) enum RemoteState {
  Current
  LocalAhead
  RemoteAhead
  Concurrent
  Diverged
  DeletedRemotely
  UpdateAvailable(AcceptRemote)
  DeletionAvailable(AcceptRemote)
  Unavailable
}

///|
pub(all) enum RemoteAcceptance {
  Opened(Model, ActivationTarget, ReplicaWrite)
  Removed(Model, ReplicaWrite)
}

///|
pub struct ActivationTarget {
  key : Key
  document : Document
  resume_hint : @source_repository.EditingDocumentHint?
}

///|
pub(all) enum RemoteOpen {
  Opened(Model, ActivationTarget)
  Superseded
}

///|
#derive(Eq, Debug)
pub(all) suberror ActionError {
  ExpiredAction
}

///|
#derive(Eq)
pub struct Model {
  priv saved : SavedDocuments
  priv records : Array[Record]
  priv visible_account : AccountId?
  priv last_autosave_id : Int32
  priv last_working_copy_version : Int32
  priv last_delete_request : Int32
}
