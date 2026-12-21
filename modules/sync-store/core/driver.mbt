///|
pub(open) trait StorageDriver {
  async fn open(Self) -> Result[StoredWorkspace, OpenFailure] noraise
  async fn save_doc(Self, Doc) -> Bool noraise
  async fn delete_doc(Self, DocumentId, AccountId?) -> Bool noraise
  async fn save_editing_hint(Self, DocumentId) -> Unit noraise = _
}

///|
impl StorageDriver with fn save_editing_hint(_self, _id) {
  ()
}

///|
pub(open) trait TransportDriver {
  async fn resolve_account(Self) -> AccountResult noraise = _
  async fn sign_out(Self) -> Bool noraise = _
  async fn discover(Self, AccountId) -> DiscoveryResult noraise = _
  async fn fetch(Self, AccountId, DocumentId) -> RemoteResult noraise = _
  async fn deliver(Self, AccountId, DocumentId, PendingOp) -> DeliveryResult noraise = _
}

///|
impl TransportDriver with fn resolve_account(_self) {
  SignedOut
}

///|
impl TransportDriver with fn sign_out(_self) {
  false
}

///|
impl TransportDriver with fn discover(_self, _account) {
  Unavailable
}

///|
impl TransportDriver with fn fetch(_self, _account, _id) {
  Unavailable
}

///|
impl TransportDriver with fn deliver(_self, _account, _id, _op) {
  Unavailable
}
