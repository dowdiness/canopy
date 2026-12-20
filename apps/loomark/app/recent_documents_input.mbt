///|
fn listed_rows(
  model : Model,
  editing : EditingDocument,
) -> Array[(ChangeTime, @recent_documents.Seed[DocumentId])] {
  let can_activate = editing.can_activate(model.workspace)
  model.workspace
  .visible_docs()
  .map(item => {
    let selection = if item.id == editing.activation.id {
      @recent_documents.Selection::Editing
    } else if can_activate && !item.deleting {
      @recent_documents.Selection::Selectable
    } else {
      @recent_documents.Selection::Blocked
    }
    let deletion = if item.remote_only {
      @recent_documents.DeletionAvailability::Blocked
    } else if item.deleting {
      @recent_documents.DeletionAvailability::Pending
    } else {
      let scope = match model.workspace.find(item.id) {
        Some(doc) if doc.account is Some(_) =>
          @recent_documents.DeletionScope::AllDevices
        _ => @recent_documents.DeletionScope::ThisBrowser
      }
      let deletable = match model.workspace.find(item.id) {
        Some(doc) => !(doc.ephemeral && doc.text == "")
        None => false
      }
      if deletable {
        @recent_documents.DeletionAvailability::Available(scope)
      } else {
        @recent_documents.DeletionAvailability::Blocked
      }
    }
    let status = if item.save_failed ||
      (
        model.workspace.find(item.id) is Some(doc) &&
        doc.save is (Dirty | Saving(_))
      ) {
      @recent_documents.RowStatus::Unsaved
    } else {
      @recent_documents.RowStatus::Saved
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
