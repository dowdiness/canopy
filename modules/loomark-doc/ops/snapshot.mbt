///|
let ops_source_id : @diagnostic.SourceId = @diagnostic.SourceId("loomark-doc-ops")

///|
#valtype
#derive(Eq, Debug)
pub struct SourceLineSpan {
  start : Int32
  end : Int32
}

///|
#derive(Eq, Hash, Debug)
pub(all) struct ScopeId(String)

///|
#derive(Eq, Debug)
pub enum ScopeKind {
  Document
  Preamble
  Section(depth~ : Int32)
}

///|
#derive(Eq, Debug)
pub struct Scope {
  id : ScopeId
  kind : ScopeKind
  title : String?
  lines : SourceLineSpan
  priv span_start : Int32
  priv span_end : Int32
  priv block_start : Int32
  priv block_end : Int32
}

///|
#derive(Eq, Debug)
pub struct DiagnosticItem {
  code : String
  message : String
  line : Int32
  column : Int32
  priv span_start : Int32
  priv span_end : Int32
}

///|
#derive(Eq, Debug)
pub(all) enum EditOp {
  Replace(scope~ : ScopeId, content~ : String)
  ReplaceExact(scope~ : ScopeId, old~ : String, new~ : String)
}

///|
#derive(Eq, Debug)
pub(all) struct EditRequest {
  expected_hash : String
  op : EditOp
}

///|
#derive(Eq, Debug)
pub suberror EditRefusal {
  StaleSource(expected_hash~ : String, actual_hash~ : String)
  UnknownScope(scope~ : ScopeId)
  EmptyMatchPattern(scope~ : ScopeId)
  NoMatch(scope~ : ScopeId)
  MultipleMatches(scope~ : ScopeId, lines~ : ReadOnlyArray[Int32])
  InvalidEncoding(reason~ : String)
  OuterStructureChanged(reason~ : String, line~ : Int32)
  NewDiagnostics(diagnostics~ : ReadOnlyArray[DiagnosticItem])
}

///|
#derive(Eq, Debug)
pub struct EditOutcome {
  source : String
  source_hash : String
  target_scope : ScopeId?
  diagnostics : ReadOnlyArray[DiagnosticItem]
}

///|
pub struct Snapshot {
  priv source : String
  priv source_hash : String
  priv document : @markdown.Document
  priv line_index : @diagnostic.LineIndex
  priv scopes : ReadOnlyArray[Scope]
  priv diagnostics : ReadOnlyArray[DiagnosticItem]
}

///|
pub fn decode_utf8(bytes : Bytes) -> String raise EditRefusal {
  for byte in bytes {
    if byte == b'\x00' {
      raise InvalidEncoding(reason="source contains NUL byte")
    }
  }
  @utf8.decode(bytes[:]) catch {
    _ => raise InvalidEncoding(reason="invalid UTF-8 byte sequence")
  }
}

///|
pub fn compute_source_hash(source : String) -> String {
  @crypto.bytes_to_hex_string(@crypto.sha256(@utf8.encode(source[:])))
}

///|
pub fn Snapshot::parse(source : String) -> Snapshot {
  let document = @markdown.parse(
    source,
    source_id=ops_source_id,
    extensions=@markdown.Extensions::task_list(),
  )
  let line_index = @diagnostic.LineIndex::LineIndex(source)
  let blocks = document.root().children()
  let scopes = build_scopes(source, blocks, line_index)
  let diagnostics = collect_diagnostics(document, line_index)
  {
    source,
    source_hash: compute_source_hash(source),
    document,
    line_index,
    scopes,
    diagnostics,
  }
}

///|
pub fn Snapshot::from_bytes(bytes : Bytes) -> Snapshot raise EditRefusal {
  Snapshot::parse(decode_utf8(bytes))
}

///|
pub fn Snapshot::source(self : Snapshot) -> String {
  self.source
}

///|
pub fn Snapshot::source_hash(self : Snapshot) -> String {
  self.source_hash
}

///|
pub fn Snapshot::scopes(self : Snapshot) -> ReadOnlyArray[Scope] {
  self.scopes
}

///|
pub fn Snapshot::diagnostics(self : Snapshot) -> ReadOnlyArray[DiagnosticItem] {
  self.diagnostics
}

///|
pub fn Snapshot::scope(self : Snapshot, id : ScopeId) -> Scope? {
  for scope in self.scopes {
    if scope.id == id {
      break Some(scope)
    }
  } nobreak {
    None
  }
}

///|
pub fn Snapshot::read_scope(
  self : Snapshot,
  id : ScopeId,
) -> String raise EditRefusal {
  guard self.scope(id) is Some(scope) else { raise UnknownScope(scope=id) }
  self.source[scope.span_start:scope.span_end].to_owned()
}
