///|
/// Everything that is stored on the device.
#derive(Eq, Debug)
pub(all) struct Stored {
  records : Array[Record]
  /// What is stored but is no record, under its key.
  unreadable : Map[String, String]
}

///|
pub(open) trait StorageDriver {
  /// `None` when the browser gives no storage.
  async fn open(Self) -> Stored? noraise
  /// Without a record, what is stored of the document is removed. What is
  /// unreadable is never lost.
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
