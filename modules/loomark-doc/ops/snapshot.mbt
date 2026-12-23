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
  span_start : Int32
  span_end : Int32
  block_start : Int32
  block_end : Int32
}

///|
#derive(Eq, Debug)
pub struct DiagnosticItem {
  code : String
  message : String
  line : Int32
  column : Int32
  span_start : Int32
  span_end : Int32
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
  intent : String?
}

///|
#derive(Eq, Debug)
pub enum EditRefusal {
  StaleSource(expected_hash~ : String, actual_hash~ : String)
  UnknownScope(scope~ : ScopeId)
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
  priv update : @markdown.DocumentUpdate
  priv line_index : @diagnostic.LineIndex
  priv scopes : ReadOnlyArray[Scope]
  priv diagnostics : ReadOnlyArray[DiagnosticItem]
}

///|
pub fn decode_utf8(bytes : Bytes) -> Result[String, EditRefusal] {
  for byte in bytes {
    if byte == b'\x00' {
      return Err(InvalidEncoding(reason="source contains NUL byte"))
    }
  }
  let text = @utf8.decode(bytes[:]) catch {
    _ => return Err(InvalidEncoding(reason="invalid UTF-8 byte sequence"))
  }
  Ok(text)
}

///|
pub fn compute_source_hash(source : String) -> String {
  @crypto.bytes_to_hex_string(@crypto.sha256(@utf8.encode(source[:])))
}

///|
fn Snapshot::from_update(
  source : String,
  update : @markdown.DocumentUpdate,
) -> Snapshot {
  let line_index = @diagnostic.LineIndex::LineIndex(source)
  let document = update.document()
  let blocks = update.top_level_blocks()
  let scopes = build_scopes(source, blocks, line_index)
  let diagnostics = collect_diagnostics(document, line_index)
  {
    source,
    source_hash: compute_source_hash(source),
    update,
    line_index,
    scopes,
    diagnostics,
  }
}

///|
pub fn Snapshot::parse(source : String) -> Snapshot {
  let parser = @markdown.IncrementalParser::IncrementalParser(
    source,
    source_id=ops_source_id,
    extensions=@markdown.Extensions::task_list(),
  )
  Snapshot::from_update(source, parser.latest_update())
}

///|
pub fn Snapshot::from_bytes(bytes : Bytes) -> Result[Snapshot, EditRefusal] {
  match decode_utf8(bytes) {
    Ok(source) => Ok(Snapshot::parse(source))
    Err(refusal) => Err(refusal)
  }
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
      return Some(scope)
    }
  }
  None
}

///|
pub fn Snapshot::read_scope(
  self : Snapshot,
  id : ScopeId,
) -> Result[String, EditRefusal] {
  match self.scope(id) {
    Some(scope) =>
      Ok(self.source[scope.span_start:scope.span_end].to_owned())
    None => Err(UnknownScope(scope=id))
  }
}
