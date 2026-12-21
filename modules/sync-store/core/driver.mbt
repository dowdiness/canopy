///|
pub(open) trait StorageDriver {
  async fn open(Self) -> Result[StoredWorkspace, OpenFailure] noraise
  async fn save_doc(Self, Doc) -> Bool noraise
  async fn commit_fork(Self, Doc, Doc) -> Bool noraise
  async fn delete_doc(Self, DocumentId, AccountId?) -> Bool noraise
  async fn save_editing_hint(Self, DocumentId) -> Unit noraise = _
}

///|
impl StorageDriver with fn save_editing_hint(_self, _id) {
  ()
}

///|
pub(open) trait TransportDriver {
  async fn resolve_account(Self) -> AccountResult noraise
  async fn sign_out(Self) -> Bool noraise
  async fn discover(Self, AccountId) -> DiscoveryResult noraise
  async fn fetch(Self, AccountId, DocumentId) -> RemoteResult noraise
  async fn deliver(Self, AccountId, DocumentId, PendingOp) -> DeliveryResult noraise
}
