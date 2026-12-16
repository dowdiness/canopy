///|
pub(all) enum AccountResult {
  SignedOut
  Resolved(@source_repository.AccountId, String)
  AccountUnavailable
}

///|
#derive(Eq, Debug)
pub enum AccountSelection {
  NoAccountSelected
  AccountSelected(@source_repository.AccountId)
}

///|
#derive(Eq, Debug)
pub enum Session {
  Resolving(Int32)
  Revoking(LogoutAttempt)
  NoAccount
  Current(@source_repository.AccountId, String)
  LogoutUnconfirmed(LogoutAttempt)
  SessionUnavailable
}

///|
#derive(Eq, Debug)
pub struct LogoutAttempt {
  priv id : Int32
  priv account : @source_repository.AccountId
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
  priv account : @source_repository.AccountId
  priv document_id : @source_repository.DocumentId
}

///|
pub fn OperationAttempt::account(self : Self) -> @source_repository.AccountId {
  self.account
}

///|
pub fn OperationAttempt::document_id(
  self : Self,
) -> @source_repository.DocumentId {
  self.document_id
}

///|
#derive(Eq, Debug)
pub struct DeliveryAttempt {
  priv id : Int32
  priv account : @source_repository.AccountId
  priv document_id : @source_repository.DocumentId
  priv operation_id : @source_repository.OperationId
}

///|
pub fn DeliveryAttempt::account(self : Self) -> @source_repository.AccountId {
  self.account
}

///|
pub fn DeliveryAttempt::document_id(
  self : Self,
) -> @source_repository.DocumentId {
  self.document_id
}

///|
#derive(Eq, Debug)
priv enum ReplicaRead {
  ResolveConflict(@source_repository.OperationId)
  Refresh(@source_repository.SavedRevision)
}

///|
#derive(Eq, Debug)
pub struct ReadAttempt {
  priv id : Int32
  priv account : @source_repository.AccountId
  priv document_id : @source_repository.DocumentId
  priv read : ReplicaRead
}

///|
pub fn ReadAttempt::account(self : Self) -> @source_repository.AccountId {
  self.account
}

///|
pub fn ReadAttempt::document_id(self : Self) -> @source_repository.DocumentId {
  self.document_id
}

///|
#derive(Eq, Debug)
pub struct RecoveryAttempt {
  priv id : Int32
  priv account : @source_repository.AccountId
  priv document_id : @source_repository.DocumentId
}

///|
pub fn RecoveryAttempt::account(self : Self) -> @source_repository.AccountId {
  self.account
}

///|
pub fn RecoveryAttempt::document_id(
  self : Self,
) -> @source_repository.DocumentId {
  self.document_id
}

///|
#derive(Eq, Debug)
pub struct SelectionIntent(Int32)

///|
#derive(Eq, Debug)
pub struct Retry {
  priv account : @source_repository.AccountId
  priv document_id : @source_repository.DocumentId
  priv failed_attempt : Int32
}

///|
pub fn Retry::account(self : Self) -> @source_repository.AccountId {
  self.account
}

///|
pub fn Retry::document_id(self : Self) -> @source_repository.DocumentId {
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
  account : @source_repository.AccountId
  document_id : @source_repository.DocumentId
}

///|
#derive(Eq, Debug)
pub struct OpenAttempt {
  priv id : Int32
  priv selection : Selection
}

///|
pub fn OpenAttempt::account(self : Self) -> @source_repository.AccountId {
  self.selection.account
}

///|
pub fn OpenAttempt::document_id(self : Self) -> @source_repository.DocumentId {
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
  Persist(@source_repository.ReplicaWrite)
}

///|
/// A selection is a demand for an openable durable Replica. Only a remote-only
/// document owns a separate fetch lifecycle here; existing Replicas continue
/// through their ordinary network lane.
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
  Prepare(OperationAttempt, @source_repository.OperationDraft)
  Deliver(DeliveryAttempt)
  Read(ReadAttempt)
  Recover(RecoveryAttempt)
}

///|
#derive(Eq, Debug)
priv struct AccountCatalog {
  account : @source_repository.AccountId
  entries : Array[@source_repository.RemoteEntry]
  observation : Observation
  discovery : DiscoveryId?
}

///|
fn AccountCatalog::AccountCatalog(
  account : @source_repository.AccountId,
) -> AccountCatalog {
  { account, entries: [], observation: Unknown, discovery: None, }
}

///|
#derive(Eq, Debug)
priv enum Catalog {
  Unbound
  Bound(AccountCatalog)
}

///|
fn Catalog::account(self : Self) -> @source_repository.AccountId? {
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
type NetworkKey = (@source_repository.AccountId, @source_repository.DocumentId)

///|
priv enum Next {
  NoWork
  Restart(Work)
  Deliver(@source_repository.PendingOperation)
  Fetch(@source_repository.SavedRevision)
  Recover
  Plan(@source_repository.OperationDraft)
}

///|
#derive(Eq, Debug)
pub(all) enum Action {
  CreateOperation(OperationAttempt)
  Deliver(DeliveryAttempt, @source_repository.PendingOperation)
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
    catalog: Catalog::Unbound,
    opening: Opening::Idle,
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
  match self.session {
    Revoking(_) => raise LookupBlocked
    _ => ()
  }
  let request_id = self.last_lookup_id + 1
  (
    {
      ..self,
      session: Resolving(request_id),
      // Retire the GET, not durability or explicit retry. A different account
      // drops the selection together with its catalog on resolution.
      opening: if self.opening is Fetching(_) {
        Idle
      } else {
        self.opening
      },
      last_lookup_id: request_id,
    },
    request_id,
  )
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
    (
      { ..self, session: NoAccount, catalog: Catalog::Unbound, },
      Some(AccountSelection::NoAccountSelected),
    )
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
  let session = match result {
    SignedOut => NoAccount
    AccountUnavailable => SessionUnavailable
    Resolved(id, name) => Current(id, name)
  }
  let account = match result {
    Resolved(id, _) => Some(AccountSelection::AccountSelected(id))
    SignedOut => Some(AccountSelection::NoAccountSelected)
    AccountUnavailable => None
  }
  let catalog = match result {
    Resolved(id, _) if self.catalog.account() == Some(id) => self.catalog
    Resolved(id, _) => Catalog::Bound(AccountCatalog(id))
    SignedOut => Catalog::Unbound
    AccountUnavailable => self.catalog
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
    Unbound => Observation::Unknown
  }
}

///|
pub fn State::discovering(self : Self) -> Bool {
  match self.catalog {
    Bound({ discovery: Some(_), .. }) => true
    Bound({ discovery: None, .. }) | Unbound => false
  }
}

///|
pub fn State::catalog(self : Self) -> Array[@source_repository.RemoteEntry] {
  match (self.session, self.catalog) {
    (Current(account, _), Bound(catalog)) if account == catalog.account =>
      catalog.entries
    _ => []
  }
}

///|
fn State::retained_remote_entry(
  self : Self,
  document_id : @source_repository.DocumentId,
) -> @source_repository.RemoteEntry? {
  guard self.catalog is Bound(catalog) else { return None }
  catalog_entry(catalog.entries, document_id)
}

///|
fn catalog_entry(
  entries : Array[@source_repository.RemoteEntry],
  id : @source_repository.DocumentId,
) -> @source_repository.RemoteEntry? {
  match
    entries.binary_search_by(entry => Compare::compare(entry.document_id(), id)) {
    Ok(index) => Some(entries[index])
    Err(_) => None
  }
}

///|
pub fn State::remote_entry(
  self : Self,
  document_id : @source_repository.DocumentId,
) -> @source_repository.RemoteEntry? {
  guard self.session is Current(account, _) &&
    self.catalog.account() == Some(account) else {
    return None
  }
  self.retained_remote_entry(document_id)
}

///|
pub fn State::remote_head(
  self : Self,
  document_id : @source_repository.DocumentId,
) -> @source_repository.RemoteHead? {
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
/// HTTP pages already arrive in order. Preserve first-seen precedence for
/// equal heads when a batch contains repeated IDs in arbitrary order.
fn ordered_entries(
  entries : Array[@source_repository.RemoteEntry],
) -> Array[@source_repository.RemoteEntry] {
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
  old : Array[@source_repository.RemoteEntry],
  fresh : Array[@source_repository.RemoteEntry],
) -> Array[@source_repository.RemoteEntry] {
  if fresh.is_empty() {
    return old
  }
  let batch = ordered_entries(fresh)
  // A single observed document needs just one search and two bulk copies.
  let first = batch[0].document_id()
  let mut i = match
    old.binary_search_by(entry => Compare::compare(entry.document_id(), first)) {
    Ok(index) | Err(index) => index
  }
  let merged : Array[@source_repository.RemoteEntry] = Array(
    capacity=old.length() + batch.length(),
  )
  merged.append(old[:i])
  for candidate in batch {
    let id = candidate.document_id()
    while i < old.length() && old[i].document_id() <= id {
      merged.push(old[i])
      i += 1
    }
    // The last head can come from either the old catalog or this batch.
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
    Selected(selection) | Persisting(selection) | Ready(selection) =>
      Some(selection)
    Fetching(attempt) | Failed(attempt) => Some(attempt.selection)
  }
}

///|
pub fn State::selection(self : Self) -> Selection? {
  self.opening.selection()
}

///|
/// Only the selected document can affect opening. Compare final heads, never
/// intermediate duplicates from the same discovery response.
fn State::opening_after_merge(
  self : Self,
  account : @source_repository.AccountId,
  merged : Array[@source_repository.RemoteEntry],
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
fn remote_advances(
  current : @source_repository.RemoteEntry?,
  remote : @source_repository.RemoteDocument,
) -> Bool {
  match (current, remote.head()) {
    (_, None) => false
    (None, Some(_)) => true
    (Some(entry), Some(head)) => head.supersedes(entry.head())
  }
}

///|
fn State::observe_remote(
  self : Self,
  account : @source_repository.AccountId,
  document_id : @source_repository.DocumentId,
  remote : @source_repository.RemoteDocument,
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
  account : @source_repository.AccountId,
  id : DiscoveryId,
  entries : Array[@source_repository.RemoteEntry]?,
) -> (Self, Bool) {
  guard self.catalog is Bound(catalog) &&
    catalog.account == account &&
    catalog.discovery == Some(id) else {
    return (self, false)
  }
  let (observation, catalog_entries, opening) = match entries {
    Some(fresh) => {
      let merged = merge_catalog(catalog.entries, fresh)
      (Observation::Observed, merged, self.opening_after_merge(account, merged))
    }
    None => (Observation::Unavailable, catalog.entries, self.opening)
  }
  (
    {
      ..self,
      catalog: Bound({
        ..catalog,
        entries: catalog_entries,
        observation,
        discovery: None,
      }),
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
  { ..self, opening: Opening::Idle, }
}

///|
pub fn State::selection_activity(self : Self) -> SelectionActivity {
  match self.opening {
    Idle | Ready(_) => SelectionActivity::Idle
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
) -> @source_repository.SavedRevision? {
  guard self.session is Current(account, _) &&
    account == selection.account &&
    self.remote_entry(selection.document_id)
    is Some(@source_repository.RemoteEntry::Present(_, revision, _, _)) else {
    return None
  }
  Some(revision)
}

///|
pub fn State::select(
  self : Self,
  document_id : @source_repository.DocumentId,
) -> Self {
  guard self.remote_entry(document_id)
    is Some(@source_repository.RemoteEntry::Present(_, _, _, _)) &&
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
/// Derive one selection step from the current catalog and authoritative
/// Replica. Existing Replicas never start a second selection-specific GET.
pub fn State::advance_selection(
  self : Self,
  replica : @source_repository.DocumentReplica?,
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
    return ({ ..self, opening: Opening::Idle, }, Wait)
  }
  match replica {
    Some(replica) if replica.account() == selection.account &&
      replica.document_id() == selection.document_id =>
      match replica.open(required) {
        @source_repository.OpenStep::Ready =>
          ({ ..self, opening: Ready(selection), }, Wait)
        Persist(write) =>
          ({ ..self, opening: Persisting(selection), }, Persist(write))
        AwaitSync => ({ ..self, opening: Selected(selection), }, Wait)
        Unavailable => ({ ..self, opening: Opening::Idle, }, Wait)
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
  remote : @source_repository.RemoteDocument,
) -> (Self, @source_repository.ReplicaWrite?) raise WorkError {
  let selection = attempt.selection
  guard self.opening == Fetching(attempt) else { raise StaleWork }
  guard self.selected_revision(selection) is Some(required) else {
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
    @source_repository.RemoteDocument::Present(revision, content) => {
      let document = @source_repository.Document::create(
        selection.document_id,
        content.text(),
        content.changed_at(),
      )
      let write = @source_repository.DocumentReplica::receive(
        selection.account,
        document,
        revision,
      ).store()
      ({ ..self, opening: Persisting(selection), }, Some(write))
    }
    Missing | Deleted(_) => ({ ..self, opening: Opening::Idle, }, None)
  }
}

///|
pub fn State::open_failed(
  self : Self,
  attempt : OpenAttempt,
) -> Self raise WorkError {
  guard self.opening == Fetching(attempt) else { raise StaleWork }
  { ..self, opening: Opening::Failed(attempt), }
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
    Idle | Selected(_) | Fetching(_) | Failed(_) | Persisting(_) => None
  }
}

///|
pub fn State::complete_selection(
  self : Self,
  intent : SelectionIntent,
) -> Self raise WorkError {
  match self.opening {
    Ready(target) if target.intent == intent =>
      { ..self, opening: Opening::Idle, }
    Idle | Selected(_) | Fetching(_) | Failed(_) | Persisting(_) | Ready(_) =>
      raise StaleWork
  }
}

///|
fn State::blocks_save(
  self : Self,
  replica : @source_repository.DocumentReplica,
) -> Bool {
  self.rejected_text.get(replica.identity()) is Some(text) &&
  replica.directive() is CreateOperation(draft) &&
  draft.content() is Save(content) &&
  content.text() == text
}

///|
pub fn State::activity(
  self : Self,
  replica : @source_repository.DocumentReplica,
) -> Activity {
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
/// Consume exactly the retry projected from the current network task. The
/// durable Replica is supplied by the aggregate after authoritative lookup.
pub fn State::retry(
  self : Self,
  durable : @source_repository.DocumentReplica,
  retry : Retry,
) -> (Self, Action) raise WorkError {
  guard durable.account() == retry.account &&
    durable.document_id() == retry.document_id &&
    self.session is Current(current, _) &&
    current == retry.account &&
    self.network.get((retry.account, retry.document_id))
    is Some(RetryPending(work)) &&
    work.attempt_id() == retry.failed_attempt &&
    work.accepts(durable) else {
    raise StaleWork
  }
  self.restart(work, durable)
}

///|
fn State::newer_revision(
  self : Self,
  replica : @source_repository.DocumentReplica,
) -> @source_repository.SavedRevision? {
  match self.remote_entry(replica.document_id()) {
    Some(entry) if entry.revision().value() > replica.observed_revision() =>
      Some(entry.revision())
    Some(_) | None => None
  }
}

///|
fn State::next(
  self : Self,
  replica : @source_repository.DocumentReplica,
) -> Next {
  let account = replica.account()
  let document_id = replica.document_id()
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
    RecoveryRequired =>
      match self.newer_revision(replica) {
        Some(revision) => Fetch(revision)
        None => Recover
      }
    CreateOperation(draft) if draft.content() is Delete => Plan(draft)
    CreateOperation(draft) =>
      match self.newer_revision(replica) {
        Some(revision) => Fetch(revision)
        None if self.blocks_save(replica) => NoWork
        None => Plan(draft)
      }
    Synchronized | UpdateAvailable(_) =>
      match self.newer_revision(replica) {
        Some(revision) => Fetch(revision)
        None => NoWork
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
    Prepare(attempt, _) => attempt.id
    Deliver(attempt) => attempt.id
    Read(attempt) => attempt.id
    Recover(attempt) => attempt.id
  }
}

///|
fn Work::accepts(
  self : Self,
  replica : @source_repository.DocumentReplica,
) -> Bool {
  match self {
    Prepare(_, draft) =>
      replica.directive() ==
      @source_repository.ReplicaDirective::CreateOperation(draft)
    Deliver(attempt) =>
      replica.directive()
      is @source_repository.ReplicaDirective::Send(operation) &&
      operation.operation_id() == attempt.operation_id
    Read({ read: ResolveConflict(operation_id), .. }) =>
      replica.directive()
      is @source_repository.ReplicaDirective::Send(operation) &&
      operation.operation_id() == operation_id
    Read({ read: Refresh(required), .. }) =>
      replica.document() is Some(_) &&
      replica.observed_revision() < required.value()
    Recover(_) =>
      replica.directive()
      is @source_repository.ReplicaDirective::RecoveryRequired
  }
}

///|
fn Work::renew(self : Self, id : Int32) -> Work {
  match self {
    Prepare(attempt, draft) =>
      Prepare(
        { id, account: attempt.account, document_id: attempt.document_id, },
        draft,
      )
    Deliver(attempt) =>
      Deliver({
        id,
        account: attempt.account,
        document_id: attempt.document_id,
        operation_id: attempt.operation_id,
      })
    Read(attempt) =>
      Read({
        id,
        account: attempt.account,
        document_id: attempt.document_id,
        read: attempt.read,
      })
    Recover(attempt) =>
      Recover({
        id,
        account: attempt.account,
        document_id: attempt.document_id,
      })
  }
}

///|
fn Work::action(
  self : Self,
  durable : @source_repository.DocumentReplica,
) -> Action raise WorkError {
  guard self.accepts(durable) else { raise StaleWork }
  match self {
    Prepare(attempt, _) => Action::CreateOperation(attempt)
    Deliver(attempt) => {
      guard durable.directive()
        is @source_repository.ReplicaDirective::Send(operation) else {
        raise StaleWork
      }
      Action::Deliver(attempt, operation)
    }
    Read(attempt) => Action::GetRemote(attempt)
    Recover(attempt) => Action::CreateRecovery(attempt)
  }
}

///|
fn State::restart(
  self : Self,
  failed : Work,
  durable : @source_repository.DocumentReplica,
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
  (
    self.replace_network(
      (durable.account(), durable.document_id()),
      Running(running),
    ),
    action,
  )
}

///|
fn State::retain_compatible_network(
  self : Self,
  replica : @source_repository.DocumentReplica,
) -> Self {
  let key = (replica.account(), replica.document_id())
  match self.network.get(key) {
    Some(Running(work) | RetryPending(work)) if !work.accepts(replica) =>
      self.remove_network(key)
    Some(_) | None => self
  }
}

///|
/// Apply eligible local text to the newest replica rather than branching
/// from the last durable value.
pub fn State::save(
  self : Self,
  replica : @source_repository.DocumentReplica,
  working : @source_repository.Document,
) -> (Self, @source_repository.ReplicaWrite?) {
  match replica.edit(working) {
    @source_repository.EditPlan::Persist(write) => {
      let self = self.retain_compatible_network(write.replica())
      (self, Some(write))
    }
    @source_repository.EditPlan::Unchanged
    | @source_repository.EditPlan::Unavailable => (self, None)
  }
}

///|
/// Persist deletion intent from the newest Replica head. Any working-copy text
/// not yet eligible for Autosave is included before deletion closes editing.
pub fn State::delete(
  self : Self,
  replica : @source_repository.DocumentReplica,
  working : @source_repository.Document,
  durable~ : @source_repository.DocumentReplica,
) -> (Self, @source_repository.LocalDeletion) {
  let deletion = replica.local_deletion(durable, working~) catch {
    _ => abort("live replica rejected deletion")
  }
  // A save receipt still applies, but a read begun for the live document
  // could turn the pending deletion back into a live conflict.
  let key = replica.identity()
  let self = match self.network.get(key) {
    Some(Running(Read(_)) | RetryPending(Read(_))) => self.remove_network(key)
    _ => self.retain_compatible_network(deletion.write.replica())
  }
  (self, deletion)
}

///|
/// Derive the next effect from durable replica and catalog facts.
pub fn State::advance(
  self : Self,
  durable : @source_repository.DocumentReplica,
) -> (Self, Action?) {
  let self = self.retain_compatible_network(durable)
  let account = durable.account()
  let document_id = durable.document_id()
  match self.next(durable) {
    Restart(work) => {
      let (self, action) = self.restart(work, durable) catch {
        _ => abort("compatible failed work must restart")
      }
      (self, Some(action))
    }
    Deliver(operation) => {
      let (self, id) = self.attempt_id()
      let attempt : DeliveryAttempt = {
        id,
        account,
        document_id,
        operation_id: operation.operation_id(),
      }
      (
        self.replace_network((account, document_id), Running(Deliver(attempt))),
        Some(Action::Deliver(attempt, operation)),
      )
    }
    Fetch(revision) => {
      let (self, id) = self.attempt_id()
      let attempt : ReadAttempt = {
        id,
        account,
        document_id,
        read: ReplicaRead::Refresh(revision),
      }
      (
        self.replace_network((account, document_id), Running(Read(attempt))),
        Some(Action::GetRemote(attempt)),
      )
    }
    Recover => {
      let (self, id) = self.attempt_id()
      let attempt : RecoveryAttempt = { id, account, document_id, }
      (
        self.replace_network((account, document_id), Running(Recover(attempt))),
        Some(Action::CreateRecovery(attempt)),
      )
    }
    Plan(draft) => {
      let (self, id) = self.attempt_id()
      let attempt : OperationAttempt = { id, account, document_id, }
      (
        self.replace_network(
          (account, document_id),
          Running(Prepare(attempt, draft)),
        ),
        Some(Action::CreateOperation(attempt)),
      )
    }
    NoWork => (self, None)
  }
}

///|
pub fn State::prepared(
  self : Self,
  attempt : OperationAttempt,
  durable : @source_repository.DocumentReplica,
  operation_id : @source_repository.OperationId,
) -> (Self, @source_repository.ReplicaWrite) raise WorkError {
  let key = (durable.account(), durable.document_id())
  guard self.network.get(key) is Some(Running(Prepare(active, draft))) &&
    active == attempt &&
    durable.directive() ==
    @source_repository.ReplicaDirective::CreateOperation(draft) else {
    raise StaleWork
  }
  let self = self.remove_network(key)
  (self, draft.start(operation_id))
}

///|
pub fn State::planning_failed(
  self : Self,
  attempt : OperationAttempt,
) -> Self raise WorkError {
  let key = (attempt.account, attempt.document_id)
  guard self.network.get(key) is Some(Running(work)) &&
    work is Prepare(active, _) &&
    active == attempt else {
    raise StaleWork
  }
  self.replace_network(key, RetryPending(work))
}

///|
fn State::delivery(
  self : Self,
  durable : @source_repository.DocumentReplica,
  attempt : DeliveryAttempt,
) -> NetworkKey raise WorkError {
  let key = (durable.account(), durable.document_id())
  guard self.network.get(key) is Some(Running(Deliver(active))) &&
    active == attempt else {
    raise StaleWork
  }
  key
}

///|
pub fn State::acknowledged(
  self : Self,
  durable : @source_repository.DocumentReplica,
  attempt : DeliveryAttempt,
  revision : @source_repository.SavedRevision,
) -> (Self, @source_repository.DeliveryReceipt) raise WorkError {
  let key = self.delivery(durable, attempt)
  (self.forget_replica(key), Accepted(attempt.operation_id, revision))
}

///|
pub fn State::delivery_failed(
  self : Self,
  durable : @source_repository.DocumentReplica,
  attempt : DeliveryAttempt,
) -> Self raise WorkError {
  let key = self.delivery(durable, attempt)
  self.replace_network(key, RetryPending(Work::Deliver(attempt)))
}

///|
pub fn State::revision_conflict(
  self : Self,
  durable : @source_repository.DocumentReplica,
  attempt : DeliveryAttempt,
) -> Self raise WorkError {
  let key = self.delivery(durable, attempt)
  let read : ReadAttempt = {
    id: attempt.id,
    account: attempt.account,
    document_id: attempt.document_id,
    read: ReplicaRead::ResolveConflict(attempt.operation_id),
  }
  self.replace_network(key, RetryPending(Work::Read(read)))
}

///|
fn State::remote_fetch(
  self : Self,
  durable : @source_repository.DocumentReplica,
  attempt : ReadAttempt,
) -> NetworkKey raise WorkError {
  let key = (durable.account(), durable.document_id())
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
  durable : @source_repository.DocumentReplica,
  attempt : ReadAttempt,
) -> Self raise WorkError {
  let key = self.remote_fetch(durable, attempt)
  self.replace_network(key, RetryPending(Work::Read(attempt)))
}

///|
pub fn State::operation_rejected(
  self : Self,
  durable : @source_repository.DocumentReplica,
  attempt : DeliveryAttempt,
  too_large~ : Bool,
) -> (Self, @source_repository.DeliveryReceipt) raise WorkError {
  let key = self.delivery(durable, attempt)
  let self = self.remove_network(key)
  let self = if too_large &&
    durable.directive() is @source_repository.ReplicaDirective::Send(operation) &&
    operation.content() is @source_repository.PendingContent::Save(content) {
    { ..self, rejected_text: self.rejected_text.insert(key, content.text()), }
  } else {
    self
  }
  (self, Rejected(attempt.operation_id))
}

///|
pub fn State::received(
  self : Self,
  durable : @source_repository.DocumentReplica,
  attempt : ReadAttempt,
  remote : @source_repository.RemoteDocument,
) -> (Self, @source_repository.ReplicaWrite?) raise WorkError {
  let key = self.remote_fetch(durable, attempt)
  let plan = match attempt.read {
    ResolveConflict(operation_id) =>
      durable.reject_conflict(operation_id, remote) catch {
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
    @source_repository.ReconcilePlan::Unchanged =>
      (self.remove_network(key), None)
    Persist(write) => (self.remove_network(key), Some(write))
  }
}

///|
pub fn State::recover(
  self : Self,
  durable : @source_repository.DocumentReplica,
  attempt : RecoveryAttempt,
  recovery_id : @source_repository.DocumentId,
) -> (Self, @source_repository.ReplicaWrite) raise WorkError {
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
  self.replace_network(key, RetryPending(Work::Recover(attempt)))
}

///|
pub extend AccountSelection with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend AccountSelection with Eq::{equal, not_equal}

///|
pub extend Action with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend Action with Eq::{equal, not_equal}

///|
pub extend Activity with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend Activity with Eq::{equal, not_equal}

///|
pub extend DeliveryAttempt with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend DeliveryAttempt with Eq::{equal, not_equal}

///|
pub extend DiscoveryId with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend DiscoveryId with Eq::{equal, not_equal}

///|
pub extend InvalidSession with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend InvalidSession with Eq::{equal, not_equal}

///|
pub extend LogoutAttempt with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend LogoutAttempt with Eq::{equal, not_equal}

///|
pub extend LookupBlocked with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend LookupBlocked with Eq::{equal, not_equal}

///|
pub extend Observation with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend Observation with Eq::{equal, not_equal}

///|
pub extend OpenAttempt with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend OpenAttempt with Eq::{equal, not_equal}

///|
pub extend OperationAttempt with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend OperationAttempt with Eq::{equal, not_equal}

///|
pub extend ReadAttempt with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend ReadAttempt with Eq::{equal, not_equal}

///|
pub extend RecoveryAttempt with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend RecoveryAttempt with Eq::{equal, not_equal}

///|
pub extend Retry with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend Retry with Eq::{equal, not_equal}

///|
pub extend SelectionActivity with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend SelectionActivity with Eq::{equal, not_equal}

///|
pub extend SelectionIntent with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend SelectionIntent with Eq::{equal, not_equal}

///|
pub extend SelectionRetry with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend SelectionRetry with Eq::{equal, not_equal}

///|
pub extend SelectionStep with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend SelectionStep with Eq::{equal, not_equal}

///|
pub extend Session with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend Session with Eq::{equal, not_equal}

///|
pub extend State with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend State with Eq::{equal, not_equal}

///|
pub extend WorkError with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend WorkError with Eq::{equal, not_equal}
