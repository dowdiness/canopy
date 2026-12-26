///|
pub(open) trait StorageDriver {
  async fn open(Self) -> Result[Array[StoredDoc], OpenFailure] noraise
  async fn save_doc(Self, StoredDoc) -> Bool noraise
  async fn commit_fork(Self, StoredDoc, StoredDoc) -> Bool noraise
  async fn delete_doc(Self, DocumentId, AccountId?) -> Bool noraise
}

///|
pub(open) trait TransportDriver {
  async fn resolve_account(Self) -> AccountResult noraise
  async fn sign_out(Self) -> Bool noraise
  async fn discover(Self, AccountId) -> DiscoveryResult noraise
  async fn fetch(Self, AccountId, DocumentId) -> RemoteResult noraise
  async fn deliver(Self, AccountId, DocumentId, PendingOp) -> DeliveryResult noraise
}
