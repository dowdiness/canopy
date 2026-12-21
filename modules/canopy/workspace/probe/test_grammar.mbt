// Minimal neutral loom grammar for TestExpr, plus the editor factory.
//
// Grammar (s-expression-ish):
//   expr := IDENT                    -> Leaf
//         | IDENT '(' expr* ')'      -> Branch(tag, children)
//   root := expr*                    -> Branch("", children)
//
// The lexer/parser/fold/projection are TOTAL over valid Unicode input: any
// run that is not an identifier or paren becomes Whitespace trivia when blank
// and a silent Error token otherwise, and unparseable spans fold to an error
// Leaf. This matters because the editor unconditionally converts the syntax
// tree to a ProjNode and assumes malformed/partial syntax still yields an AST
// (e.g. sync_editor_text_wbtest inserts emoji / ZWJ). Malformed UTF-16 is
// rejected by the text facade before reaching this grammar.

// === Tokens ===

///|
#derive(Eq, Debug)
enum TestToken {
  Ident
  LParen
  RParen
  Whitespace
  Error
  Eof
}

///|
impl Show for TestToken with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
impl @seam.ToRawKind for TestToken with fn to_raw(self) {
  @seam.RawKind(
    match self {
      Ident => 0
      LParen => 1
      RParen => 2
      Whitespace => 3
      Error => 4
      Eof => 5
    },
  )
}

///|
impl @loom.TokenKinds for TestToken with fn eof() {
  Eof
}

///|
impl @loom.TokenKinds for TestToken with fn error() {
  Error
}

///|
impl @loom.TokenKinds for TestToken with fn trivia() {
  [Whitespace]
}

// === Syntax kinds ===

///|
#derive(Eq, Debug)
enum TestKind {
  IdentToken
  LParenToken
  RParenToken
  WhitespaceToken
  ErrorToken
  EofToken
  RootNode
  LeafNode
  BranchNode
  ErrorNode
}

///|
impl @seam.ToRawKind for TestKind with fn to_raw(self) {
  @seam.RawKind(
    match self {
      IdentToken => 0
      LParenToken => 1
      RParenToken => 2
      WhitespaceToken => 3
      ErrorToken => 4
      EofToken => 5
      RootNode => 6
      LeafNode => 7
      BranchNode => 8
      ErrorNode => 9
    },
  )
}

///|
impl @seam.FromRawKind for TestKind with fn from_raw(raw) {
  match raw.0 {
    0 => IdentToken
    1 => LParenToken
    2 => RParenToken
    3 => WhitespaceToken
    4 => ErrorToken
    5 => EofToken
    6 => RootNode
    7 => LeafNode
    8 => BranchNode
    _ => ErrorNode
  }
}

///|
impl @loom.SyntaxKinds for TestKind with fn root() {
  RootNode
}

///|
impl @loom.SyntaxKinds for TestKind with fn error() {
  ErrorNode
}

// === Lexer (total over arbitrary input) ===

///|
fn is_ident_unit(unit : UInt16) -> Bool {
  unit is ('a'..<='z' | 'A'..<='Z' | '0'..<='9' | '_')
}

///|
fn is_blank_unit(unit : UInt16) -> Bool {
  unit is (' ' | '\t' | '\n' | '\r')
}

///|
/// One token from the front of `rest`. A run of blanks is trivia and a run of
/// anything else that is neither an identifier nor a paren is one silent
/// Error token, so the lexer reports no diagnostic of its own.
fn lex_test_step(rest : StringView) -> @loom.LexStep[TestToken] {
  guard rest.length() > 0 else { return Done }
  let run = (matches : (UInt16) -> Bool) => {
    let mut len = 1
    while len < rest.length() && matches(rest[len]) {
      len += 1
    }
    len
  }
  match rest[0] {
    '(' => Token(LParen, len=1)
    ')' => Token(RParen, len=1)
    unit if is_ident_unit(unit) => Token(Ident, len=run(is_ident_unit))
    unit if is_blank_unit(unit) => Token(Whitespace, len=run(is_blank_unit))
    _ =>
      Token(
        Error,
        len=run(unit => {
          !(unit is ('(' | ')')) && !is_ident_unit(unit) && !is_blank_unit(unit)
        }),
      )
  }
}

// === Parser ===

///|
fn test_parse_root(ctx : @loom.SyntaxContext[TestToken, TestKind]) -> Unit {
  while !ctx.at_eof() {
    if ctx.at(Ident) {
      parse_test_expr(ctx)
    } else {
      ctx.bump_as_error()
    }
  }
}

///|
fn test_parse_empty_diagnostic_root(
  ctx : @loom.SyntaxContext[TestToken, TestKind],
) -> Unit {
  if ctx.at_eof() {
    ctx.error_at_current(
      "empty source",
      code=@diagnostic.DiagnosticCode("test.empty-source"),
    )
  } else {
    test_parse_root(ctx)
  }
}

///|
fn parse_test_expr(ctx : @loom.SyntaxContext[TestToken, TestKind]) -> Unit {
  if ctx.peek_ahead(1) is LParen {
    ignore(
      ctx.node(BranchNode, () => {
        ctx.bump(IdentToken)
        ctx.bump(LParenToken)
        while !ctx.at_eof() && !ctx.at(RParen) {
          if ctx.at(Ident) {
            parse_test_expr(ctx)
          } else {
            ctx.bump_as_error()
          }
        }
        if ctx.at(RParen) {
          ctx.bump(RParenToken)
        } else {
          // Unclosed '(' is the one structural error TestExpr reports, so the
          // editor's generic "get_errors reflects diagnostics / clears on fix"
          // contract is testable. Garbage chars stay silent, so totality is
          // unaffected.
          ctx.error_at_current("unclosed '('")
        }
      }),
    )
  } else {
    ignore(ctx.node(LeafNode, () => ctx.bump(IdentToken)))
  }
}

// === Fold (CST -> TestExpr) ===

///|
fn test_cst_ident(node : @seam.CstNode) -> String {
  match node.token(IdentToken) {
    Some(token) => token.text().to_owned()
    None => ""
  }
}

///|
fn test_fold_node(
  node : @seam.CstNode,
  recurse : (@seam.CstNode) -> TestExpr,
) -> TestExpr {
  let kind : TestKind = @seam.FromRawKind::from_raw(node.kind())
  match kind {
    RootNode =>
      Branch("", ReadOnlyArray::from_iter(node.children().map(recurse)))
    BranchNode =>
      Branch(
        test_cst_ident(node),
        ReadOnlyArray::from_iter(node.children().map(recurse)),
      )
    LeafNode => Leaf(test_cst_ident(node))
    ErrorNode => Leaf("<error>")
    _ => Leaf("<unknown>")
  }
}

// === Grammar ===

///|
let test_language : @loom.Language[TestToken, TestKind] = @loom.Language(
  lexer=@loom.Lexer::Stateless(lex_test_step),
  parse=test_parse_root,
  reuse_threshold=0,
)

///|
let empty_diagnostic_test_language : @loom.Language[TestToken, TestKind] = @loom.Language(
  lexer=@loom.Lexer::Stateless(lex_test_step),
  parse=test_parse_empty_diagnostic_root,
  reuse_threshold=0,
)

///|
/// The parser and its TestExpr AST over `language`.
fn test_parser(
  source_id : @diagnostic.SourceId,
  source : String,
  runtime : @incr.Runtime?,
  language : @loom.Language[TestToken, TestKind],
) -> (@reactive.ReactiveParser, @incr.Derived[TestExpr]) {
  let parser = @reactive.ReactiveParser(source, language, source_id~, runtime?)
  (parser, parser.derive_ast(test_fold_node))
}

// === Projection (SyntaxNode -> ProjNode[TestExpr]) ===

///|
fn test_node_ident(node : @seam.SyntaxNode) -> String {
  match node.token(IdentToken) {
    Some(token) => token.text().to_owned()
    None => ""
  }
}

///|
fn syntax_to_test_proj(
  node : @seam.SyntaxNode,
  counter : Ref[Int32],
) -> @core.ProjNode[TestExpr] {
  let kind : TestKind = @seam.FromRawKind::from_raw(node.kind())
  match kind {
    LeafNode => @core.ProjNode::leaf(Leaf(test_node_ident(node)), node, counter)
    // RootNode is the implicit document Branch (empty tag); a BranchNode
    // carries the identifier tag. Otherwise both fold their children the
    // same way.
    BranchNode | RootNode => {
      let tag = if kind is RootNode { "" } else { test_node_ident(node) }
      let kids : Array[@core.ProjNode[TestExpr]] = node
        .children()
        .map(child => syntax_to_test_proj(child, counter))
        .collect()
      let values : Array[TestExpr] = kids.map(kid => kid.kind)
      @core.ProjNode::branch(
        Branch(tag, ReadOnlyArray::from_array(values)),
        node.start(),
        node.end(),
        kids,
        counter,
      )
    }
    ErrorNode => @core.ProjNode::leaf(Leaf("<error>"), node, counter)
    _ => @core.ProjNode::leaf(Leaf("<unknown>"), node, counter)
  }
}

///|
/// Memo builder for the TestExpr projection pipeline (3 memos, no
/// language-specific token sub-spans — the no-op filler leaves node ranges
/// to the generic machinery).
fn build_test_projection_memos(
  parser : @reactive.ReactiveParser,
) -> (
  @incr.Derived[@core.ProjNode[TestExpr]?],
  @incr.Derived[Map[@core.NodeId, @core.ProjNode[TestExpr]]],
  @incr.Derived[@core.SourceMap],
) {
  @core.build_projection_memos(
    parser.runtime(),
    parser.syntax_tree(),
    syntax_to_test_proj,
    fn(_source_map, _syntax, _proj) {  },
    reconcile_node=(old, new, counter, trace_ref) => {
      @core.reconcile(test_expr_ops, old, new, counter, trace_ref~)
    },
    label="testexpr",
  )
}

///|
/// Adapt the neutral projection pipeline to `SyncEditor::new_with_builder`.
/// The probe language emits no identity hints and owns no companion extras.
fn build_test_editor_parts(
  parser : @reactive.ReactiveParser,
  _ast : @incr.Derived[TestExpr],
  _identity_hints : @core.IdentityHintConsumer,
) -> (
  @incr.Derived[@core.ProjNode[TestExpr]?],
  @incr.Derived[Map[@core.NodeId, @core.ProjNode[TestExpr]]],
  @incr.Derived[@core.SourceMap],
  @editor.LanguageCapabilities[TestExpr],
  Unit,
) {
  let memos = build_test_projection_memos(parser)
  (memos.0, memos.1, memos.2, @editor.LanguageCapabilities(test_expr_ops), ())
}

// === Editor factory ===

///|
/// Construct a language-agnostic editor over the neutral TestExpr grammar,
/// with no eval / decorations / annotations capabilities.
/// Raises `TextError::EmptyReplicaId` when `agent_id` is empty.
pub fn new_test_editor(
  agent_id : String,
  capture_timeout_ms~ : Int32 = 500,
  parent_runtime? : @incr.Runtime,
) -> @editor.SyncEditor[TestExpr] raise {
  let (editor, _) = @editor.SyncEditor::new_with_builder(
    agent_id,
    (source_id, source, runtime) => {
      test_parser(source_id, source, runtime, test_language)
    },
    build_test_editor_parts,
    capture_timeout_ms~,
    parent_runtime?,
  )
  editor
}

///|
/// Construct a test-only editor whose empty source emits one structured
/// diagnostic. This keeps the default neutral grammar unchanged while allowing
/// consumers to verify that they do not suppress diagnostics by source length.
pub fn new_empty_diagnostic_test_editor(
  agent_id : String,
) -> @editor.SyncEditor[TestExpr] raise {
  let (editor, _) = @editor.SyncEditor::new_with_builder(
    agent_id,
    (source_id, source, runtime) => {
      test_parser(source_id, source, runtime, empty_diagnostic_test_language)
    },
    build_test_editor_parts,
  )
  editor
}

///|
/// Construct an editor whose initial parse and `replace_source` seeds are
/// valid, while incremental publication passes a wrong-length `ChangeSet` to
/// `parser.apply_changes` to exercise Loom's real `@loom.SourceMismatch`
/// rollback path. This is test infrastructure for Canopy's terminal-parser
/// contract; production construction never diverges.
pub fn new_parser_failure_test_editor(
  agent_id : String,
) -> @editor.SyncEditor[TestExpr] raise {
  let (editor, _) = @editor.SyncEditor::new_with_builder(
    agent_id,
    (source_id, source, runtime) => {
      test_parser(source_id, source, runtime, test_language)
    },
    build_test_editor_parts,
    publish_changes=(parser, _changes) => {
      let wrong = try! @text_change.ChangeSet::empty(
        parser.current_snapshot().source.length() + 1,
      )
      parser.apply_changes(wrong)
    },
  )
  editor
}

///|
/// Read the parsed TestExpr AST (the fold result); empty source yields the
/// empty document Branch("", []).
pub fn get_test_ast(
  editor : @editor.SyncEditor[TestExpr],
) -> TestExpr raise Failure {
  match editor.get_tree() {
    Some(ast) => ast
    None => Branch("", [])
  }
}
