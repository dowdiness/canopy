// Neutral TestExpr AST for the editor's language-agnostic test fixture.
//
// This is the contract that proves `editor/` works with ANY AST type, not a
// specific language. The redesign proposal ("Dependency and boundary rules")
// requires editor tests to stop importing `lang/*`; TestExpr + its loom
// grammar (see test_grammar.mbt) is the neutral replacement.
//
// The enum and its kind operations mirror the fixture in
// `core/test_expr_wbtest.mbt` (which is `priv` and so cannot be imported),
// re-exported here as a `pub` surface for editor blackbox + whitebox tests.
// `Branch` children are a `ReadOnlyArray` because the parser publishes the
// AST through a memoized cell that hands out the same value to every reader.

///|
#derive(Debug, Eq)
pub(all) enum TestExpr {
  Leaf(String)
  Branch(String, ReadOnlyArray[TestExpr])
}

///|
pub impl Show for TestExpr with fn output(self, logger) {
  match self {
    Leaf(s) => {
      logger.write_string("Leaf(")
      logger.write_string(@debug.to_string(s))
      logger.write_string(")")
    }
    Branch(tag, cs) => {
      logger.write_string("Branch(")
      logger.write_string(@debug.to_string(tag))
      logger.write_string(", [")
      for i, child in cs {
        if i > 0 {
          logger.write_string(", ")
        }
        Show::output(child, logger)
      }
      logger.write_string("])")
    }
  }
}

///|
pub fn TestExpr::children(self : TestExpr) -> ReadOnlyArray[TestExpr] {
  match self {
    Leaf(_) => []
    Branch(_, cs) => cs
  }
}

///|
fn test_expr_unparse(expr : TestExpr) -> String {
  match expr {
    Leaf(s) => s
    Branch(tag, cs) =>
      tag + "(" + cs.iter().map(test_expr_unparse).collect().join(" ") + ")"
  }
}

///|
/// How generic projection code reads TestExpr node kinds.
pub let test_expr_ops : @core.ProjKindOps[TestExpr] = @core.ProjKindOps(
  same_kind=(left, right) => {
    match (left, right) {
      (Leaf(_), Leaf(_)) => true
      (Branch(_, _), Branch(_, _)) => true
      _ => false
    }
  },
  kind_tag=expr => {
    match expr {
      Leaf(_) => "Leaf"
      Branch(_, _) => "Branch"
    }
  },
  label=expr => {
    match expr {
      Leaf(s) => s
      Branch(tag, _) => tag
    }
  },
  placeholder=_ => "?",
  unparse=test_expr_unparse,
  is_error=_ => false,
)

///|
pub impl ToJson for TestExpr with fn to_json(self) {
  match self {
    Leaf(s) => Json::string(s)
    Branch(tag, _) => Json::string(tag)
  }
}
