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
  match (resource, verb) {
    ("account", "GET") => ShowAccount
    ("account", _) => raise Refused(MethodNotAllowed(allow="GET"))
    ("documents", "GET") => ReadDocuments(List)
    ("documents", _) => raise Refused(MethodNotAllowed(allow="GET"))
    ([.. "documents/", .. id], "GET") => ReadDocuments(Open(document_id(id)))
    ([.. "documents/", .. id], "PUT") => ChangeDocument(document_id(id), Save)
    ([.. "documents/", .. id], "DELETE") =>
      ChangeDocument(document_id(id), Delete)
    ([.. "documents/", ..], _) =>
      raise Refused(MethodNotAllowed(allow="GET, PUT, DELETE"))
    ("cli-tokens", "GET") => ListCliTokens
    ("cli-tokens", "POST") => ChangeCliTokens(Create)
    ("cli-tokens", _) => raise Refused(MethodNotAllowed(allow="GET, POST"))
    ([.. "cli-tokens/", .. id], "DELETE") =>
      ChangeCliTokens(Revoke(id=cli_token_id(id)))
    ([.. "cli-tokens/", ..], _) =>
      raise Refused(MethodNotAllowed(allow="DELETE"))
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

///|
/// A token ID is one part of the path, whether or not such a token exists.
fn cli_token_id(id : StringView) -> String raise Refused {
  guard id =~ re"^[^/]+$" else { raise Refused(NotFound) }
  id.to_owned()
}
