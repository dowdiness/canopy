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
  /// Put `record` where `expected` is, in one step with looking whether it is
  /// there, and tell the other tabs. No record is nothing stored. What is
  /// unreadable is never lost.
  async fn write(Self, DocumentId, expected~ : Record?, record~ : Record?) -> WriteResult noraise
  /// Call the function whenever another tab has stored something of a document.
  /// The answer ends it.
  fn watch(Self, (DocumentId) -> Unit) -> () -> Unit
}

///|
pub(open) trait TransportDriver {
  async fn resolve_account(Self) -> AccountResult noraise
  async fn sign_out(Self) -> Bool noraise
  async fn discover(Self, AccountId) -> DiscoveryResult noraise
  async fn fetch(Self, AccountId, DocumentId) -> RemoteResult noraise
  async fn deliver(Self, AccountId, DocumentId, Operation) -> DeliveryResult noraise
}
