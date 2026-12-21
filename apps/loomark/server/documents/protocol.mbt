///|
const MAX_TEXT_BYTES : Int32 = @protocol.MAX_TEXT_BYTES

///|
const MAX_REQUEST_BYTES : Int32 = @protocol.MAX_REQUEST_BYTES

///|
fn decode_mutation(value : Json, deleting~ : Bool) -> @store.Mutation? {
  try {
    match @protocol.decode_mutation(value, deleting~) {
      Some({ id, base_revision, content: Delete, }) =>
        Some(@store.Mutation(id.value(), base_revision.value(), None))
      Some({ id, base_revision, content: Save(text, changed_at), }) =>
        Some(
          @store.Mutation(
            id.value(),
            base_revision.value(),
            Some(@store.Content(text, changed_at.value())),
          ),
        )
      None => None
    }
  } catch {
    _ => None
  }
}

///|
fn metadata_json(value : @store.Metadata) -> Json {
  let id = @protocol.DocumentId::parse(value.id) catch {
    _ => abort("invalid stored document id")
  }
  let rev = @protocol.SavedRevision::parse(value.revision) catch {
    _ => abort("invalid stored revision")
  }
  let entry : @protocol.RemoteEntry = match value.summary {
    Some(s) => {
      let t = @protocol.ChangeTime::parse(s.changed_at) catch {
        _ => abort("invalid stored changed_at")
      }
      Present(id, rev, s.preview, t)
    }
    None => Deleted(id, rev)
  }
  @protocol.encode_remote_entry(entry)
}

///|
fn document_json(value : @store.Document) -> Json {
  let id = @protocol.DocumentId::parse(value.id) catch {
    _ => abort("invalid stored document id")
  }
  let rev = @protocol.SavedRevision::parse(value.revision) catch {
    _ => abort("invalid stored revision")
  }
  let doc : @protocol.RemoteDocument = match value.content {
    Some(c) => {
      let t = @protocol.ChangeTime::parse(c.changed_at) catch {
        _ => abort("invalid stored changed_at")
      }
      Present(rev, c.text, t)
    }
    None => Deleted(rev)
  }
  @protocol.encode_remote_document(id, doc).unwrap()
}

///|
fn receipt_json(id : String, op_id : String, revision : Double) -> Json {
  let doc_id = @protocol.DocumentId::parse(id) catch {
    _ => abort("invalid receipt document id")
  }
  let operation_id = @protocol.OperationId::parse(op_id) catch {
    _ => abort("invalid receipt operation id")
  }
  let rev = @protocol.SavedRevision::parse(revision) catch {
    _ => abort("invalid receipt revision")
  }
  @protocol.encode_receipt({ id: doc_id, operation_id, revision: rev, })
}
