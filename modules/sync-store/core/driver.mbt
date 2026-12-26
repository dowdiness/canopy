///|
pub(open) trait StorageDriver {
  async fn open(Self) -> Result[Array[Record], OpenFailure] noraise
  /// Without a record, what is stored of the document is removed.
  async fn write(Self, DocumentId, Record?) -> Bool noraise
}

///|
pub(open) trait TransportDriver {
  async fn resolve_account(Self) -> AccountResult noraise
  async fn sign_out(Self) -> Bool noraise
  async fn discover(Self, AccountId) -> DiscoveryResult noraise
  async fn fetch(Self, AccountId, DocumentId) -> RemoteResult noraise
  async fn deliver(Self, AccountId, DocumentId, Operation) -> DeliveryResult noraise
}
