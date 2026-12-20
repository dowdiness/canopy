///|
fn listed_rows(
  model : Model,
  editing : EditingDocument,
) -> Array[(ChangeTime, @recent_documents.Seed[DocumentId])] {
  let can_activate = editing.can_activate(model.workspace)
  model.workspace
  .visible_docs()
  .map(item => {
    let doc = model.workspace.find(item.id)
    let selection : @recent_documents.Selection = if item.id ==
      editing.activation.id &&
      !(model.screen is Browsing(_)) {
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
        Some(doc) if !(doc.ephemeral && doc.text == "") =>
          Available(
            if doc.account is Some(_) {
              AllDevices
            } else {
              ThisBrowser
            },
          )
        _ => Blocked
      }
    }
    let status : @recent_documents.RowStatus = if item.save_failed ||
      (doc is Some(doc) && doc.save is (Dirty | Saving(_))) {
      Unsaved
    } else {
      Saved
    }
    (
      item.changed_at,
      @recent_documents.Seed::Seed(
        docid=item.id,
        source=item.text,
        selection~,
        deletion~,
        status~,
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
