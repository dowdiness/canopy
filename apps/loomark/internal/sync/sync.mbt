///|
using @source_repository {
  type AccountId,
  type DeliveryReceipt,
  type Document,
  type DocumentId,
  type DocumentReplica,
  type EditPlan,
  type LocalDeletion,
  type OpenStep,
  type OperationDraft,
  type OperationId,
  type PendingContent,
  type PendingOperation,
  type ReconcilePlan,
  type RemoteDocument,
  type RemoteEntry,
  type RemoteHead,
  type ReplicaDirective,
  type ReplicaWrite,
  type SavedRevision,
}

///|
pub(all) enum AccountResult {
  SignedOut
  Resolved(AccountId, String)
  AccountUnavailable
}

///|
#derive(Eq, Debug)
pub enum AccountSelection {
  NoAccountSelected
  AccountSelected(AccountId)
}

///|
#derive(Eq, Debug)
pub enum Session {
  Resolving(Int32)
  Revoking(LogoutAttempt)
  NoAccount
  Current(AccountId, String)
  LogoutUnconfirmed(LogoutAttempt)
  SessionUnavailable
}

///|
#derive(Eq, Debug)
pub struct LogoutAttempt {
  priv id : Int32
  priv account : AccountId
  priv name : String
}

///|
pub fn LogoutAttempt::name(self : Self) -> String {
  self.name
}

///|
#derive(Eq, Debug)
pub struct DiscoveryId(Int32)

///|
#derive(Eq, Debug)
pub struct OperationAttempt {
  priv id : Int32
  priv account : AccountId
  priv document_id : DocumentId
}

///|
pub fn OperationAttempt::account(self : Self) -> AccountId {
  self.account
}

///|
pub fn OperationAttempt::document_id(self : Self) -> DocumentId {
  self.document_id
}

///|
#derive(Eq, Debug)
pub struct DeliveryAttempt {
  priv id : Int32
  priv account : AccountId
  priv document_id : DocumentId
  priv operation_id : OperationId
}

///|
pub fn DeliveryAttempt::account(self : Self) -> AccountId {
  self.account
}

///|
pub fn DeliveryAttempt::document_id(self : Self) -> DocumentId {
  self.document_id
}

///|
#derive(Eq, Debug)
priv enum ReplicaRead {
  ResolveConflict(OperationId)
  Refresh(SavedRevision)
}

///|
#derive(Eq, Debug)
pub struct ReadAttempt {
  priv id : Int32
  priv account : AccountId
  priv document_id : DocumentId
  priv read : ReplicaRead
}

///|
pub fn ReadAttempt::account(self : Self) -> AccountId {
  self.account
}

///|
pub fn ReadAttempt::document_id(self : Self) -> DocumentId {
  self.document_id
}

///|
#derive(Eq, Debug)
pub struct RecoveryAttempt {
  priv id : Int32
  priv account : AccountId
  priv document_id : DocumentId
}

///|
pub fn RecoveryAttempt::account(self : Self) -> AccountId {
  self.account
}

///|
pub fn RecoveryAttempt::document_id(self : Self) -> DocumentId {
  self.document_id
}

///|
#derive(Eq, Debug)
pub struct SelectionIntent(Int32)

///|
#derive(Eq, Debug)
pub struct Retry {
  priv account : AccountId
  priv document_id : DocumentId
  priv failed_attempt : Int32
}

///|
pub fn Retry::account(self : Self) -> AccountId {
  self.account
}

///|
pub fn Retry::document_id(self : Self) -> DocumentId {
  self.document_id
}

///|
#derive(Eq, Debug)
pub enum Activity {
  Idle
  Working
  Retryable(Retry)
  Blocked
}

///|
#derive(Eq, Debug)
pub(all) enum Observation {
  Unknown
  Observed
  Unavailable
}

///|
#derive(Eq, Debug)
pub struct Selection {
  intent : SelectionIntent
  account : AccountId
  document_id : DocumentId
}

///|
#derive(Eq, Debug)
pub struct OpenAttempt {
  priv id : Int32
  priv selection : Selection
}

///|
pub fn OpenAttempt::account(self : Self) -> AccountId {
  self.selection.account
}

///|
pub fn OpenAttempt::document_id(self : Self) -> DocumentId {
  self.selection.document_id
}

///|
#derive(Eq, Debug)
pub enum SelectionRetry {
  Initial(OpenAttempt)
  Refresh(SelectionIntent, Retry)
}

///|
#derive(Eq, Debug)
pub enum SelectionActivity {
  Idle
  Working
  Retryable(SelectionRetry)
}

///|
#derive(Eq, Debug)
pub(all) enum SelectionStep {
  Wait
  Fetch(OpenAttempt)
  Persist(ReplicaWrite)
}

///|
#derive(Eq, Debug)
priv enum Opening {
  Idle
  Selected(Selection)
  Fetching(OpenAttempt)
  Failed(OpenAttempt)
  Persisting(Selection)
  Ready(Selection)
}

///|
#derive(Eq, Debug)
priv enum Work {
  Prepare(OperationAttempt, OperationDraft)
  Deliver(DeliveryAttempt)
  Read(ReadAttempt)
  Recover(RecoveryAttempt)
}

///|
#derive(Eq, Debug)
priv struct AccountCatalog {
  account : AccountId
  entries : Array[RemoteEntry]
  observation : Observation
  discovery : DiscoveryId?
}

///|
fn AccountCatalog::AccountCatalog(account : AccountId) -> AccountCatalog {
  { account, entries: [], observation: Unknown, discovery: None, }
}

///|
#derive(Eq, Debug)
priv enum Catalog {
  Unbound
  Bound(AccountCatalog)
}

///|
fn Catalog::account(self : Self) -> AccountId? {
  match self {
    Unbound => None
    Bound(catalog) => Some(catalog.account)
  }
}

///|
#derive(Eq, Debug)
priv enum NetworkState {
  Running(Work)
  RetryPending(Work)
}

///|
type NetworkKey = (AccountId, DocumentId)

///|
priv enum Next {
  NoWork
  Restart(Work)
  Deliver(PendingOperation)
  Fetch(SavedRevision)
  Recover
  Plan(OperationDraft)
}

///|
#derive(Eq, Debug)
pub(all) enum Action {
  CreateOperation(OperationAttempt)
  Deliver(DeliveryAttempt, PendingOperation)
  GetRemote(ReadAttempt)
  OpenRemote(OpenAttempt)
  CreateRecovery(RecoveryAttempt)
}

///|
#derive(Eq, Debug)
pub(all) suberror WorkError {
  StaleWork
}

///|
#derive(Eq, Debug)
pub(all) suberror LookupBlocked {
  LookupBlocked
}

///|
#derive(Eq, Debug)
pub(all) suberror InvalidSession {
  InvalidSession
}

///|
#derive(Eq, Debug)
pub struct State {
  priv session : Session
  priv catalog : Catalog
  priv opening : Opening
  priv network : @sorted_map.SortedMap[NetworkKey, NetworkState]
  priv rejected_text : @sorted_map.SortedMap[NetworkKey, String]
  priv last_lookup_id : Int32
  priv last_logout_id : Int32
  priv last_discovery_id : Int32
  priv last_attempt_id : Int32
  priv last_selection_intent : Int32
}

///|
pub fn State::State() -> State {
  {
    session: SessionUnavailable,
    catalog: Unbound,
    opening: Idle,
    network: @sorted_map.SortedMap::empty(),
    rejected_text: @sorted_map.SortedMap::empty(),
    last_lookup_id: 0,
    last_logout_id: 0,
    last_discovery_id: 0,
    last_attempt_id: 0,
    last_selection_intent: 0,
  }
}

///|
pub fn State::session(self : Self) -> Session {
  self.session
}

///|
pub fn State::begin_lookup(self : Self) -> (Self, Int32) raise LookupBlocked {
  if self.session is Revoking(_) {
    raise LookupBlocked
  }
  let id = self.last_lookup_id + 1
  let opening = if self.opening is Fetching(_) {
    Opening::Idle
  } else {
    self.opening
  }
  ({ ..self, session: Resolving(id), opening, last_lookup_id: id, }, id)
}

///|
pub fn State::begin_logout(
  self : Self,
) -> (Self, LogoutAttempt) raise InvalidSession {
  let (account, name) = match self.session {
    Current(account, name) => (account, name)
    LogoutUnconfirmed(attempt) => (attempt.account, attempt.name)
    _ => raise InvalidSession
  }
  let id = self.last_logout_id + 1
  let attempt : LogoutAttempt = { id, account, name, }
  ({ ..self, session: Revoking(attempt), last_logout_id: id, }, attempt)
}

///|
pub fn State::logged_out(
  self : Self,
  attempt : LogoutAttempt,
  confirmed : Bool,
) -> (Self, AccountSelection?) raise WorkError {
  guard self.session == Revoking(attempt) else { raise StaleWork }
  if confirmed {
    ({ ..self, session: NoAccount, catalog: Unbound, }, Some(NoAccountSelected))
  } else {
    ({ ..self, session: LogoutUnconfirmed(attempt), }, None)
  }
}

///|
pub fn State::resolved(
  self : Self,
  request_id : Int32,
  result : AccountResult,
) -> (Self, AccountSelection?) {
  guard self.session == Resolving(request_id) else { return (self, None) }
  let (session, account, catalog) = match result {
    SignedOut => (Session::NoAccount, Some(NoAccountSelected), Catalog::Unbound)
    AccountUnavailable => (SessionUnavailable, None, self.catalog)
    Resolved(id, name) => {
      let catalog = if self.catalog.account() == Some(id) {
        self.catalog
      } else {
        Bound(AccountCatalog(id))
      }
      (Current(id, name), Some(AccountSelected(id)), catalog)
    }
  }
  let opening = if catalog.account() == self.catalog.account() {
    self.opening
  } else {
    Idle
  }
  ({ ..self, session, catalog, opening, }, account)
}

///|
pub fn State::observation(self : Self) -> Observation {
  match self.catalog {
    Bound(catalog) => catalog.observation
    Unbound => Unknown
  }
}

///|
pub fn State::discovering(self : Self) -> Bool {
  self.catalog is Bound({ discovery: Some(_), .. })
}

///|
pub fn State::catalog(self : Self) -> Array[RemoteEntry] {
  match (self.session, self.catalog) {
    (Current(account, _), Bound(catalog)) if account == catalog.account =>
      catalog.entries
    _ => []
  }
}

///|
fn catalog_entry(entries : Array[RemoteEntry], id : DocumentId) -> RemoteEntry? {
  match entries.binary_search_by(e => Compare::compare(e.document_id(), id)) {
    Ok(index) => Some(entries[index])
    Err(_) => None
  }
}

///|
fn State::retained_remote_entry(
  self : Self,
  document_id : DocumentId,
) -> RemoteEntry? {
  guard self.catalog is Bound(catalog) else { return None }
  catalog_entry(catalog.entries, document_id)
}

///|
pub fn State::remote_entry(
  self : Self,
  document_id : DocumentId,
) -> RemoteEntry? {
  guard self.session is Current(account, _) &&
    self.catalog.account() == Some(account) else {
    return None
  }
  self.retained_remote_entry(document_id)
}

///|
pub fn State::remote_head(self : Self, document_id : DocumentId) -> RemoteHead? {
  self.remote_entry(document_id).map(entry => entry.head())
}

///|
pub fn State::begin_discovery(self : Self) -> (Self, DiscoveryId?) {
  guard self.session is Current(account, _) &&
    self.catalog is Bound(catalog) &&
    catalog.account == account else {
    return (self, None)
  }
  let value = self.last_discovery_id + 1
  let id = DiscoveryId(value)
  (
    {
      ..self,
      catalog: Bound({ ..catalog, discovery: Some(id), }),
      last_discovery_id: value,
    },
    Some(id),
  )
}

///|
fn ordered_entries(entries : Array[RemoteEntry]) -> Array[RemoteEntry] {
  for i in 1..<entries.length() {
    if entries[i - 1].document_id() > entries[i].document_id() {
      let sorted = entries.copy()
      sorted
      .mut_view()
      .stable_sort_by((a, b) => {
        Compare::compare(a.document_id(), b.document_id())
      })
      return sorted
    }
  }
  entries
}

///|
fn merge_catalog(
  old : Array[RemoteEntry],
  fresh : Array[RemoteEntry],
) -> Array[RemoteEntry] {
  if fresh.is_empty() {
    return old
  }
  let batch = ordered_entries(fresh)
  let first = batch[0].document_id()
  let mut i = match
    old.binary_search_by(e => Compare::compare(e.document_id(), first)) {
    Ok(index) | Err(index) => index
  }
  let merged : Array[RemoteEntry] = Array(
    capacity=old.length() + batch.length(),
  )
  merged.append(old[:i])
  for candidate in batch {
    let id = candidate.document_id()
    while i < old.length() && old[i].document_id() <= id {
      merged.push(old[i])
      i += 1
    }
    if merged.last() is Some(prior) && prior.document_id() == id {
      if candidate.head().supersedes(prior.head()) {
        merged[merged.length() - 1] = candidate
      }
    } else {
      merged.push(candidate)
    }
  }
  merged.append(old[i:])
  merged
}

///|
fn Opening::selection(self : Self) -> Selection? {
  match self {
    Idle => None
    Selected(s) | Persisting(s) | Ready(s) => Some(s)
    Fetching(a) | Failed(a) => Some(a.selection)
  }
}

///|
pub fn State::selection(self : Self) -> Selection? {
  self.opening.selection()
}

///|
fn State::opening_after_merge(
  self : Self,
  account : AccountId,
  merged : Array[RemoteEntry],
) -> Opening {
  guard self.selection() is Some(selection) &&
    selection.account == account &&
    catalog_entry(merged, selection.document_id) is Some(entry) &&
    self.retained_remote_entry(selection.document_id) != Some(entry) else {
    return self.opening
  }
  match (entry, self.opening) {
    (Deleted(_, _), _) => Idle
    (Present(_, _, _, _), Ready(_)) => Selected(selection)
    _ => self.opening
  }
}

///|
fn remote_advances(current : RemoteEntry?, remote : RemoteDocument) -> Bool {
  match (current, remote.head()) {
    (_, None) => false
    (None, Some(_)) => true
    (Some(entry), Some(head)) => head.supersedes(entry.head())
  }
}

///|
fn State::observe_remote(
  self : Self,
  account : AccountId,
  document_id : DocumentId,
  remote : RemoteDocument,
) -> Self {
  guard self.catalog is Bound(catalog) &&
    catalog.account == account &&
    remote_advances(self.retained_remote_entry(document_id), remote) &&
    remote.entry(document_id) is Some(entry) else {
    return self
  }
  let entries = merge_catalog(catalog.entries, [entry])
  {
    ..self,
    catalog: Bound({ ..catalog, entries, }),
    opening: self.opening_after_merge(account, entries),
  }
}

///|
pub fn State::discovered(
  self : Self,
  account : AccountId,
  id : DiscoveryId,
  entries : Array[RemoteEntry]?,
) -> (Self, Bool) {
  guard self.catalog is Bound(catalog) &&
    catalog.account == account &&
    catalog.discovery == Some(id) else {
    return (self, false)
  }
  let (observation, entries, opening) = match entries {
    Some(fresh) => {
      let merged = merge_catalog(catalog.entries, fresh)
      (Observation::Observed, merged, self.opening_after_merge(account, merged))
    }
    None => (Unavailable, catalog.entries, self.opening)
  }
  (
    {
      ..self,
      catalog: Bound({ ..catalog, entries, observation, discovery: None, }),
      opening,
    },
    true,
  )
}

///|
fn State::attempt_id(self : Self) -> (Self, Int32) {
  let value = self.last_attempt_id + 1
  ({ ..self, last_attempt_id: value, }, value)
}

///|
pub fn State::cancel_selection(self : Self) -> Self {
  { ..self, opening: Idle, }
}

///|
pub fn State::selection_activity(self : Self) -> SelectionActivity {
  match self.opening {
    Idle | Ready(_) => Idle
    Fetching(_) | Persisting(_) => Working
    Failed(attempt) => Retryable(Initial(attempt))
    Selected({ intent, account, document_id, }) =>
      match self.network.get((account, document_id)) {
        Some(RetryPending(Read({ id, read: Refresh(_), .. }))) =>
          Retryable(
            Refresh(intent, { account, document_id, failed_attempt: id, }),
          )
        _ => Working
      }
  }
}

///|
fn State::selected_revision(
  self : Self,
  selection : Selection,
) -> SavedRevision? {
  guard self.session is Current(account, _) &&
    account == selection.account &&
    self.remote_entry(selection.document_id) is Some(Present(_, revision, _, _)) else {
    return None
  }
  Some(revision)
}

///|
pub fn State::select(self : Self, document_id : DocumentId) -> Self {
  guard self.remote_entry(document_id) is Some(Present(_, _, _, _)) &&
    self.session is Current(account, _) else {
    return self
  }
  let intent_value = self.last_selection_intent + 1
  {
    ..self,
    opening: Selected({
      intent: SelectionIntent(intent_value),
      account,
      document_id,
    }),
    last_selection_intent: intent_value,
  }
}

///|
pub fn State::advance_selection(
  self : Self,
  replica : DocumentReplica?,
) -> (Self, SelectionStep) {
  let selection = match self.opening {
    Selected(selection) | Persisting(selection) => selection
    Fetching(attempt) | Failed(attempt) if replica is Some(candidate) &&
      candidate.account() == attempt.selection.account &&
      candidate.document_id() == attempt.selection.document_id =>
      attempt.selection
    Idle | Fetching(_) | Failed(_) | Ready(_) => return (self, Wait)
  }
  guard self.selected_revision(selection) is Some(required) else {
    return ({ ..self, opening: Idle, }, Wait)
  }
  match replica {
    Some(replica) if replica.account() == selection.account &&
      replica.document_id() == selection.document_id =>
      match replica.open(required) {
        OpenStep::Ready => ({ ..self, opening: Ready(selection), }, Wait)
        Persist(write) =>
          ({ ..self, opening: Persisting(selection), }, Persist(write))
        AwaitSync => ({ ..self, opening: Selected(selection), }, Wait)
        Unavailable => ({ ..self, opening: Idle, }, Wait)
      }
    Some(_) => (self, Wait)
    None => {
      let (self, id) = self.attempt_id()
      let attempt : OpenAttempt = { id, selection, }
      ({ ..self, opening: Fetching(attempt), }, Fetch(attempt))
    }
  }
}

///|
pub fn State::opened(
  self : Self,
  attempt : OpenAttempt,
  remote : RemoteDocument,
) -> (Self, ReplicaWrite?) raise WorkError {
  let selection = attempt.selection
  guard self.opening == Fetching(attempt) &&
    self.selected_revision(selection) is Some(required) else {
    raise StaleWork
  }
  guard remote.revision() >= required.value() else {
    return ({ ..self, opening: Failed(attempt), }, None)
  }
  let self = self.observe_remote(
    selection.account,
    selection.document_id,
    remote,
  )
  match remote {
    Present(revision, content) => {
      let doc = Document::create(
        selection.document_id,
        content.text(),
        content.changed_at(),
      )
      let write = DocumentReplica::receive(selection.account, doc, revision).store()
      ({ ..self, opening: Persisting(selection), }, Some(write))
    }
    Missing | Deleted(_) => ({ ..self, opening: Idle, }, None)
  }
}

///|
pub fn State::open_failed(
  self : Self,
  attempt : OpenAttempt,
) -> Self raise WorkError {
  guard self.opening == Fetching(attempt) else { raise StaleWork }
  { ..self, opening: Failed(attempt), }
}

///|
pub fn State::retry_open(
  self : Self,
  failed : OpenAttempt,
) -> (Self, Action) raise WorkError {
  let selection = failed.selection
  guard self.opening == Failed(failed) &&
    self.selected_revision(selection) is Some(_) else {
    raise StaleWork
  }
  let (self, id) = self.attempt_id()
  let attempt : OpenAttempt = { id, selection, }
  ({ ..self, opening: Fetching(attempt), }, OpenRemote(attempt))
}

///|
pub fn State::has_selection(self : Self) -> Bool {
  !(self.opening is Idle)
}

///|
pub fn State::ready_selection(self : Self) -> Selection? {
  match self.opening {
    Ready(selection) => Some(selection)
    _ => None
  }
}

///|
pub fn State::complete_selection(
  self : Self,
  intent : SelectionIntent,
) -> Self raise WorkError {
  guard self.opening is Ready(target) && target.intent == intent else {
    raise StaleWork
  }
  { ..self, opening: Idle, }
}

///|
fn State::blocks_save(self : Self, replica : DocumentReplica) -> Bool {
  self.rejected_text.get(replica.identity()) is Some(text) &&
  replica.directive() is CreateOperation(draft) &&
  draft.content() is Save(content) &&
  content.text() == text
}

///|
pub fn State::activity(self : Self, replica : DocumentReplica) -> Activity {
  let (account, document_id) = replica.identity()
  match self.network.get((account, document_id)) {
    Some(Running(work)) if work.accepts(replica) => Working
    Some(RetryPending(work)) if work.accepts(replica) =>
      Retryable({ account, document_id, failed_attempt: work.attempt_id(), })
    _ if self.blocks_save(replica) => Blocked
    _ => Idle
  }
}

///|
pub fn State::retry(
  self : Self,
  durable : DocumentReplica,
  retry : Retry,
) -> (Self, Action) raise WorkError {
  let key = (retry.account, retry.document_id)
  guard durable.identity() == key &&
    self.session is Current(current, _) &&
    current == retry.account &&
    self.network.get(key) is Some(RetryPending(work)) &&
    work.attempt_id() == retry.failed_attempt &&
    work.accepts(durable) else {
    raise StaleWork
  }
  self.restart(work, durable)
}

///|
fn State::newer_revision(
  self : Self,
  replica : DocumentReplica,
) -> SavedRevision? {
  match self.remote_entry(replica.document_id()) {
    Some(entry) if entry.revision().value() > replica.observed_revision() =>
      Some(entry.revision())
    _ => None
  }
}

///|
fn State::next(self : Self, replica : DocumentReplica) -> Next {
  let (account, document_id) = replica.identity()
  guard self.session is Current(current, _) && current == account else {
    return NoWork
  }
  match self.network.get((account, document_id)) {
    Some(RetryPending(work)) => return Restart(work)
    Some(Running(_)) => return NoWork
    None => ()
  }
  match replica.directive() {
    Send(operation) => Deliver(operation)
    CreateOperation(draft) if draft.content() is Delete => Plan(draft)
    directive =>
      match self.newer_revision(replica) {
        Some(revision) => Fetch(revision)
        None =>
          match directive {
            RecoveryRequired => Recover
            CreateOperation(draft) if !self.blocks_save(replica) => Plan(draft)
            _ => NoWork
          }
      }
  }
}

///|
fn State::remove_network(self : Self, key : NetworkKey) -> Self {
  { ..self, network: self.network.remove(key), }
}

///|
pub fn State::forget_replica(self : Self, key : NetworkKey) -> Self {
  {
    ..self,
    network: self.network.remove(key),
    rejected_text: self.rejected_text.remove(key),
  }
}

///|
fn State::replace_network(
  self : Self,
  key : NetworkKey,
  state : NetworkState,
) -> Self {
  { ..self, network: self.network.insert(key, state), }
}

///|
fn Work::attempt_id(self : Self) -> Int32 {
  match self {
    Prepare(a, _) => a.id
    Deliver(a) => a.id
    Read(a) => a.id
    Recover(a) => a.id
  }
}

///|
fn Work::accepts(self : Self, replica : DocumentReplica) -> Bool {
  match self {
    Prepare(_, draft) =>
      replica.directive() == ReplicaDirective::CreateOperation(draft)
    Deliver(attempt) =>
      replica.directive() is ReplicaDirective::Send(op) &&
      op.operation_id() == attempt.operation_id
    Read({ read: ResolveConflict(op_id), .. }) =>
      replica.directive() is ReplicaDirective::Send(op) &&
      op.operation_id() == op_id
    Read({ read: Refresh(required), .. }) =>
      replica.document() is Some(_) &&
      replica.observed_revision() < required.value()
    Recover(_) => replica.directive() is ReplicaDirective::RecoveryRequired
  }
}

///|
fn Work::renew(self : Self, id : Int32) -> Work {
  match self {
    Prepare(a, draft) => Prepare({ ..a, id, }, draft)
    Deliver(a) => Deliver({ ..a, id, })
    Read(a) => Read({ ..a, id, })
    Recover(a) => Recover({ ..a, id, })
  }
}

///|
fn Work::action(
  self : Self,
  durable : DocumentReplica,
) -> Action raise WorkError {
  guard self.accepts(durable) else { raise StaleWork }
  match self {
    Prepare(a, _) => Action::CreateOperation(a)
    Deliver(a) => {
      guard durable.directive() is ReplicaDirective::Send(op) else {
        raise StaleWork
      }
      Action::Deliver(a, op)
    }
    Read(a) => Action::GetRemote(a)
    Recover(a) => Action::CreateRecovery(a)
  }
}

///|
fn State::restart(
  self : Self,
  failed : Work,
  durable : DocumentReplica,
) -> (Self, Action) raise WorkError {
  let (self, id) = self.attempt_id()
  let running = match (failed, self.newer_revision(durable)) {
    (Read(attempt), Some(current)) if attempt.read is Refresh(previous) =>
      Read({
        ..attempt,
        id,
        read: Refresh(
          if current.value() > previous.value() {
            current
          } else {
            previous
          },
        ),
      })
    _ => failed.renew(id)
  }
  let action = running.action(durable)
  (self.replace_network(durable.identity(), Running(running)), action)
}

///|
fn State::retain_compatible_network(
  self : Self,
  replica : DocumentReplica,
) -> Self {
  let key = replica.identity()
  match self.network.get(key) {
    Some(Running(work) | RetryPending(work)) if !work.accepts(replica) =>
      self.remove_network(key)
    _ => self
  }
}

///|
pub fn State::save(
  self : Self,
  replica : DocumentReplica,
  working : Document,
) -> (Self, ReplicaWrite?) {
  match replica.edit(working) {
    EditPlan::Persist(write) =>
      (self.retain_compatible_network(write.replica()), Some(write))
    Unchanged | Unavailable => (self, None)
  }
}

///|
pub fn State::delete(
  self : Self,
  replica : DocumentReplica,
  working : Document,
  durable~ : DocumentReplica,
) -> (Self, LocalDeletion) {
  let deletion = replica.local_deletion(durable, working~) catch {
    _ => abort("live replica rejected deletion")
  }
  let key = replica.identity()
  let self = match self.network.get(key) {
    Some(Running(Read(_)) | RetryPending(Read(_))) => self.remove_network(key)
    _ => self.retain_compatible_network(deletion.write.replica())
  }
  (self, deletion)
}

///|
pub fn State::advance(
  self : Self,
  durable : DocumentReplica,
) -> (Self, Action?) {
  let self = self.retain_compatible_network(durable)
  let (account, document_id) = durable.identity()
  let key = (account, document_id)
  match self.next(durable) {
    NoWork => (self, None)
    Restart(work) => {
      let (self, action) = self.restart(work, durable) catch {
        _ => abort("compatible failed work must restart")
      }
      (self, Some(action))
    }
    next => {
      let (self, id) = self.attempt_id()
      let (work, action) = match next {
        Deliver(op) => {
          let a : DeliveryAttempt = {
            id,
            account,
            document_id,
            operation_id: op.operation_id(),
          }
          (Work::Deliver(a), Action::Deliver(a, op))
        }
        Fetch(rev) => {
          let a : ReadAttempt = {
            id,
            account,
            document_id,
            read: Refresh(rev),
          }
          (Work::Read(a), Action::GetRemote(a))
        }
        Recover => {
          let a : RecoveryAttempt = { id, account, document_id, }
          (Work::Recover(a), Action::CreateRecovery(a))
        }
        Plan(draft) => {
          let a : OperationAttempt = { id, account, document_id, }
          (Work::Prepare(a, draft), Action::CreateOperation(a))
        }
        NoWork | Restart(_) => abort("unreachable")
      }
      (self.replace_network(key, Running(work)), Some(action))
    }
  }
}

///|
pub fn State::prepared(
  self : Self,
  attempt : OperationAttempt,
  durable : DocumentReplica,
  operation_id : OperationId,
) -> (Self, ReplicaWrite) raise WorkError {
  let key = durable.identity()
  guard self.network.get(key) is Some(Running(Prepare(active, draft))) &&
    active == attempt &&
    durable.directive() == ReplicaDirective::CreateOperation(draft) else {
    raise StaleWork
  }
  (self.remove_network(key), draft.start(operation_id))
}

///|
pub fn State::planning_failed(
  self : Self,
  attempt : OperationAttempt,
) -> Self raise WorkError {
  let key = (attempt.account, attempt.document_id)
  guard self.network.get(key) is Some(Running(Prepare(active, _) as work)) &&
    active == attempt else {
    raise StaleWork
  }
  self.replace_network(key, RetryPending(work))
}

///|
fn State::delivery(
  self : Self,
  durable : DocumentReplica,
  attempt : DeliveryAttempt,
) -> NetworkKey raise WorkError {
  let key = durable.identity()
  guard self.network.get(key) is Some(Running(Deliver(active))) &&
    active == attempt else {
    raise StaleWork
  }
  key
}

///|
pub fn State::acknowledged(
  self : Self,
  durable : DocumentReplica,
  attempt : DeliveryAttempt,
  revision : SavedRevision,
) -> (Self, DeliveryReceipt) raise WorkError {
  let key = self.delivery(durable, attempt)
  (self.forget_replica(key), Accepted(attempt.operation_id, revision))
}

///|
pub fn State::delivery_failed(
  self : Self,
  durable : DocumentReplica,
  attempt : DeliveryAttempt,
) -> Self raise WorkError {
  let key = self.delivery(durable, attempt)
  self.replace_network(key, RetryPending(Deliver(attempt)))
}

///|
pub fn State::revision_conflict(
  self : Self,
  durable : DocumentReplica,
  attempt : DeliveryAttempt,
) -> Self raise WorkError {
  let key = self.delivery(durable, attempt)
  let read : ReadAttempt = {
    id: attempt.id,
    account: attempt.account,
    document_id: attempt.document_id,
    read: ResolveConflict(attempt.operation_id),
  }
  self.replace_network(key, RetryPending(Read(read)))
}

///|
fn State::remote_fetch(
  self : Self,
  durable : DocumentReplica,
  attempt : ReadAttempt,
) -> NetworkKey raise WorkError {
  let key = durable.identity()
  guard self.network.get(key) is Some(Running(Read(active))) &&
    Work::Read(active).accepts(durable) &&
    active == attempt else {
    raise StaleWork
  }
  key
}

///|
pub fn State::remote_failed(
  self : Self,
  durable : DocumentReplica,
  attempt : ReadAttempt,
) -> Self raise WorkError {
  let key = self.remote_fetch(durable, attempt)
  self.replace_network(key, RetryPending(Read(attempt)))
}

///|
pub fn State::operation_rejected(
  self : Self,
  durable : DocumentReplica,
  attempt : DeliveryAttempt,
  too_large~ : Bool,
) -> (Self, DeliveryReceipt) raise WorkError {
  let key = self.delivery(durable, attempt)
  let self = self.remove_network(key)
  let self = if too_large &&
    durable.directive() is ReplicaDirective::Send(op) &&
    op.content() is PendingContent::Save(content) {
    { ..self, rejected_text: self.rejected_text.insert(key, content.text()), }
  } else {
    self
  }
  (self, Rejected(attempt.operation_id))
}

///|
pub fn State::received(
  self : Self,
  durable : DocumentReplica,
  attempt : ReadAttempt,
  remote : RemoteDocument,
) -> (Self, ReplicaWrite?) raise WorkError {
  let key = self.remote_fetch(durable, attempt)
  let plan = match attempt.read {
    ResolveConflict(op_id) =>
      durable.reject_conflict(op_id, remote) catch {
        RevisionMismatch =>
          return (self.replace_network(key, RetryPending(Read(attempt))), None)
        _ => raise StaleWork
      }
    Refresh(expected) => {
      guard remote.revision() >= expected.value() else {
        return (self.replace_network(key, RetryPending(Read(attempt))), None)
      }
      durable.reconcile(remote)
    }
  }
  let self = self.observe_remote(
    durable.account(),
    durable.document_id(),
    remote,
  )
  match plan {
    ReconcilePlan::Unchanged => (self.remove_network(key), None)
    Persist(write) => (self.remove_network(key), Some(write))
  }
}

///|
pub fn State::recover(
  self : Self,
  durable : DocumentReplica,
  attempt : RecoveryAttempt,
  recovery_id : DocumentId,
) -> (Self, ReplicaWrite) raise WorkError {
  let key = durable.identity()
  guard self.network.get(key) is Some(Running(Recover(active))) &&
    Work::Recover(active).accepts(durable) &&
    active == attempt else {
    raise StaleWork
  }
  let write = durable.fork(recovery_id) catch { _ => raise StaleWork }
  (self.remove_network(key), write)
}

///|
pub fn State::recovery_failed(
  self : Self,
  attempt : RecoveryAttempt,
) -> Self raise WorkError {
  let key = (attempt.account, attempt.document_id)
  guard self.network.get(key) is Some(Running(Recover(active))) &&
    active == attempt else {
    raise StaleWork
  }
  self.replace_network(key, RetryPending(Recover(attempt)))
}
