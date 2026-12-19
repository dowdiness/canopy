///|
#derive(Eq)
priv struct RemoteDocuments {
  account : AccountId
  entries : Array[@source_repository.RemoteEntry]
  excluded : Array[DocumentId]
  can_activate : Bool
}

///|
fn remote_documents(model : Model) -> RemoteDocuments? {
  guard model.page is Editing(editing) &&
    model.sync().session() is Current(account, _) else {
    return None
  }
  let entries = model.sync().catalog()
  if entries.is_empty() {
    return None
  }
  Some({
    account,
    entries,
    excluded: editing.documents.catalog_exclusions(account),
    can_activate: editing.can_activate(),
  })
}

///|
fn remote_document_seeds(
  remote : RemoteDocuments?,
) -> Array[(IndexKey, @recent_documents.Seed[Key])] {
  guard remote is Some(remote) else { return [] }
  // Build the hash index only after the reactive input has changed.
  let excluded = Set(remote.excluded[:])
  remote.entries.filter_map(entry => {
    guard entry
      is @source_repository.RemoteEntry::Present(id, _, preview, changed_at) else {
      return None
    }
    guard !excluded.contains(id) else { return None }
    Some(
      (
        IndexKey(changed_at, id),
        @recent_documents.Seed::Seed(
          docid=Key::replica(remote.account, id),
          source=preview,
          selection=if remote.can_activate {
            @recent_documents.Selection::Selectable
          } else {
            @recent_documents.Selection::Blocked
          },
          deletion=@recent_documents.DeletionAvailability::Blocked,
          status=@recent_documents.RowStatus::Saved,
        ),
      ),
    )
  })
}

///|
/// Resolve app state into the narrow Recent documents feature input.
/// A document being deleted keeps its entry, showing its Pending deletion,
/// until it is gone.
fn recent_document_seeds(
  editing : EditingDocument,
  remote : Array[(IndexKey, @recent_documents.Seed[Key])],
) -> @vector.Vector[@recent_documents.Seed[Key]] {
  @vector.Vector(
    listed_rows(editing, remote, item => item.source).map(row => row.1)[:],
  )
}

///|
/// Every listed document with its index key, most recently changed first.
fn listed_rows(
  editing : EditingDocument,
  remote : Array[(IndexKey, @recent_documents.Seed[Key])],
  text : (@documents.ListedDocument) -> String,
) -> Array[(IndexKey, @recent_documents.Seed[Key])] {
  let can_activate = editing.can_activate()
  let saved = editing.documents
    .recent()
    .map(item => {
      let {
        key: id,
        save_status: save,
        delete_status: deletion_status,
        index_key,
        ..
      } = item
      let selection = if id == editing.activation.key {
        @recent_documents.Selection::Editing
      } else if can_activate && deletion_status != DeletePending {
        @recent_documents.Selection::Selectable
      } else {
        @recent_documents.Selection::Blocked
      }
      let deletion = {
        let scope = match id {
          Key::Source(_) => @recent_documents.DeletionScope::ThisBrowser
          Key::Replica(_, _) => @recent_documents.DeletionScope::AllDevices
        }
        match deletion_status {
          @documents.DeleteStatus::Deletable =>
            @recent_documents.DeletionAvailability::Available(scope)
          @documents.DeleteStatus::DeleteFailed(_) =>
            @recent_documents.DeletionAvailability::Failed(scope)
          @documents.DeleteStatus::DeletePersistenceFailed(_) =>
            @recent_documents.DeletionAvailability::Failed(scope)
          @documents.DeleteStatus::NotDeletable =>
            @recent_documents.DeletionAvailability::Blocked
          @documents.DeleteStatus::DeletePending =>
            @recent_documents.DeletionAvailability::Pending
        }
      }
      let status = match save {
        @documents.SaveStatus::Clean => @recent_documents.RowStatus::Saved
        _ => @recent_documents.RowStatus::Unsaved
      }
      (
        index_key,
        @recent_documents.Seed::Seed(
          docid=id,
          source=text(item),
          selection~,
          deletion~,
          status~,
        ),
      )
    })
  let rows = saved + remote
  rows.sort_by_key(row => row.0)
  rows
}
