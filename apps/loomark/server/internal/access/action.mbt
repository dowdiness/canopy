///|
/// What a request asks Loomark to do. The outer case is the kind of authority
/// it needs; the payload is the detail.
#derive(Eq, Debug)
pub(all) enum Action {
  ShowAccount
  ReadDocuments(DocumentQuery)
  ChangeDocument(@protocol.DocumentId, DocumentChange)
  ListCliTokens
  ChangeCliTokens(CliTokenChange)
}

///|
#derive(Eq, Debug)
pub(all) enum DocumentQuery {
  List
  Open(@protocol.DocumentId)
}

///|
#derive(Eq, Debug)
pub(all) enum DocumentChange {
  Save
  Delete
}

///|
#derive(Eq, Debug)
pub(all) enum CliTokenChange {
  Create
  Revoke(id~ : String)
}

///|
pub fn Action::requested_by(
  verb~ : String,
  path~ : String,
) -> Action raise Refused {
  guard path is [.. "/api/", .. resource] else { raise Refused(NotFound) }
  match (verb, resource) {
    ("GET", "account") => ShowAccount
    ("GET", "documents") => ReadDocuments(List)
    ("GET", [.. "documents/", .. id]) => ReadDocuments(Open(document_id(id)))
    ("PUT", [.. "documents/", .. id]) => ChangeDocument(document_id(id), Save)
    ("DELETE", [.. "documents/", .. id]) =>
      ChangeDocument(document_id(id), Delete)
    ("GET", "cli-tokens") => ListCliTokens
    ("POST", "cli-tokens") => ChangeCliTokens(Create)
    ("DELETE", [.. "cli-tokens/", .. id]) =>
      ChangeCliTokens(Revoke(id=id.to_owned()))
    (
      _,
      "account"
      | "documents"
      | "cli-tokens"
      | [.. "documents/", ..]
      | [.. "cli-tokens/", ..],
    ) => raise Refused(MethodNotAllowed)
    _ => raise Refused(NotFound)
  }
}

///|
/// An impossible Document ID names no document.
fn document_id(id : StringView) -> @protocol.DocumentId raise Refused {
  @protocol.DocumentId::parse(id.to_owned()) catch {
    _ => raise Refused(NotFound)
  }
}
