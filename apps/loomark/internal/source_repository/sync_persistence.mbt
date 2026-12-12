///|
/// The deletion carries working text for a remote conflict. Local failure
/// restores only edits admitted before deletion, never an unconfirmed draft.
#derive(Eq, Debug)
pub struct LocalDeletion {
  write : ReplicaWrite
  priv live : DocumentReplica
  priv durable : DocumentReplica
}

///|
pub fn DocumentReplica::local_deletion(
  self : Self,
  durable : Self,
  working~ : Document,
) -> LocalDeletion raise DeletionUnavailable {
  let target = match self.edit(working) {
    Persist(write) => write.replica()
    Unchanged | Unavailable => self
  }
  { write: target.request_deletion(), live: self, durable, }
}

///|
pub fn LocalDeletion::after_commit(
  self : Self,
  stored : DocumentReplica,
) -> Self {
  { ..self, durable: stored, }
}

///|
/// A preceding write may have committed while deletion waited. Retiring
/// its unsent operation at the same generation requires a newer generation.
pub fn LocalDeletion::restore(self : Self) -> DocumentReplica? {
  if self.live == self.durable {
    None
  } else if self.live.generation == self.durable.generation {
    Some(self.live.advance())
  } else {
    Some(self.live)
  }
}

///|
#derive(Eq, Debug)
pub(all) enum DeliveryReceipt {
  Accepted(OperationId, SavedRevision)
  Rejected(OperationId)
}

///|
pub fn DeliveryReceipt::apply(
  self : Self,
  replica : DocumentReplica,
) -> ReplicaWrite raise ReceiptMismatch {
  match self {
    Accepted(id, revision) => replica.acknowledge(id, revision)
    Rejected(id) => replica.reject_operation(id)
  }
}

///|
/// Both branches must retire the same save, but only the deletion branch
/// carries the working text. Never infer the live branch from a storage write.
pub fn LocalDeletion::with_receipt(
  self : Self,
  receipt : DeliveryReceipt,
) -> Self raise ReceiptMismatch {
  {
    ..self,
    write: receipt.apply(self.write.replica()),
    live: receipt.apply(self.live).replica(),
  }
}

///|
pub fn ReplicaWrite::coalesce(
  self : Self,
  newer : ReplicaWrite,
) -> ReplicaWrite {
  match (self, newer) {
    (Fork(_, recovery), Store(replica)) =>
      if replica.recovery_document_id() == Some(recovery.id()) {
        Fork(replica, recovery)
      } else {
        Store(replica)
      }
    (PromoteSource(_), Store(replica)) => PromoteSource(replica)
    (_, newer) => newer
  }
}
