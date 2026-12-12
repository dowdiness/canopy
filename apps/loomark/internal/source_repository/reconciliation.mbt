///|
fn reconcile_scan(
  entries : Array[@indexed_db.Entry],
) -> (SavedDocuments, Document?) {
  let mut documents = @sorted_map.SortedMap::empty()
  let mut accounts = @sorted_map.SortedMap::empty()
  let issues : Array[RepositoryIssue] = []
  let mut editing : DocumentId? = None
  for entry in entries {
    match entry {
      @indexed_db.Entry::StringRecord(key, encoded) =>
        if key == EDITING_DOCUMENT_KEY {
          editing = Some(DocumentId::parse(encoded)) catch { _ => None }
        } else if key.strip_prefix(SOURCE_KEY_PREFIX) is Some(_) {
          match decode_document(key, encoded) {
            Some(document) if !documents.contains(document.id()) =>
              documents = documents.insert(document.id(), document)
            _ => issues.push(InvalidSource(key))
          }
        } else if key.strip_prefix(REPLICA_KEY_PREFIX) is Some(_) {
          match decode_replica(key, encoded) {
            Some(replica) => {
              let (account, id) = replica.identity()
              let group = accounts
                .get(account)
                .unwrap_or(@sorted_map.SortedMap::empty())
              if group.contains(id) {
                issues.push(InvalidDocumentReplica(key))
              } else {
                accounts = accounts.insert(account, group.insert(id, replica))
              }
            }
            None => issues.push(InvalidDocumentReplica(key))
          }
        } else if key.strip_prefix("source/v") is Some(_) {
          issues.push(UnsupportedSourceSchema(key))
        } else {
          issues.push(UnknownRecord(key))
        }
      @indexed_db.Entry::UnsupportedValue(key) =>
        if key.strip_prefix(SOURCE_KEY_PREFIX) is Some(_) {
          issues.push(InvalidSource(key))
        } else if key.strip_prefix(REPLICA_KEY_PREFIX) is Some(_) {
          issues.push(InvalidDocumentReplica(key))
        } else if key == EDITING_DOCUMENT_KEY {
          ()
        } else {
          issues.push(UnsupportedRecord(key))
        }
      @indexed_db.Entry::UnsupportedKey(position) =>
        issues.push(UnsupportedKey(position))
    }
  }
  let saved : SavedDocuments = { documents, accounts, issues_value: issues, }
  let selected = match editing.bind(id => saved.find(id)) {
    Some(document) => Some(document)
    None => first_in_index(saved.all(), Document::index_key)
  }
  (saved, selected)
}
