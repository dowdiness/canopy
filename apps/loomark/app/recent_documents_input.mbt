///|
fn listed_rows(
  model : Model,
  editing : EditingDocument,
) -> Array[(ChangeTime, @recent_documents.Seed[DocumentId])] {
  let can_activate = model.can_change_document()
  model.workspace
  .visible_docs()
  .map(item => {
    let doc = model.workspace.find(item.id)
    let selection : @recent_documents.Selection = if item.id == editing.id() {
      Editing
    } else if can_activate && !item.deleting {
      Selectable
    } else {
      Blocked
    }
    let deletion : @recent_documents.DeletionAvailability = if item.remote_only {
      Blocked
    } else if item.deleting {
      Pending
    } else {
      match doc {
        Some(doc) =>
          Available(
            if doc.account() is Some(_) {
              AllDevices
            } else {
              ThisBrowser
            },
          )
        _ => Blocked
      }
    }
    let status : @recent_documents.RowStatus = if item.saved {
      Saved
    } else {
      Unsaved
    }
    (
      item.changed_at,
      @recent_documents.Seed::Seed(
        docid=item.id,
        source=item.text,
        selection~,
        deletion~,
        status~,
        opening=if model.place.waits_for() != Some(item.id) {
          Idle
        } else if model.failed_download() == Some(item.id) {
          Retryable
        } else {
          Loading
        },
      ),
    )
  })
}

///|
fn recent_document_seeds(
  model : Model,
  editing : EditingDocument,
) -> @vector.Vector[@recent_documents.Seed[DocumentId]] {
  @vector.Vector(listed_rows(model, editing).map(row => row.1)[:])
}
