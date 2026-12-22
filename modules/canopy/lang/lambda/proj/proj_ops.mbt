// Kind operations for @ast.Term, ported from Loom 277544f
// examples/lambda/ast/proj_traits*.mbt.

///|
fn lambda_same_kind(left : @ast.Term, right : @ast.Term) -> Bool {
  match (left, right) {
    (Int(_), Int(_)) => true
    (Var(_), Var(_)) => true
    (Lam(_, _), Lam(_, _)) => true
    (App(_, _), App(_, _)) => true
    (Bop(_, _, _), Bop(_, _, _)) => true
    (If(_, _, _), If(_, _, _)) => true
    (LetDef(_, _), LetDef(_, _)) => true
    (Module(_, _), Module(_, _)) => true
    (Unit, Unit) => true
    (Error(_), Error(_)) => true
    (Unbound(_), Unbound(_)) => true
    (Hole(_), Hole(_)) => true
    _ => false
  }
}

///|
fn lambda_kind_tag(term : @ast.Term) -> String {
  match term {
    Int(_) => "Int"
    Var(_) => "Var"
    Lam(_, _) => "Lam"
    App(_, _) => "App"
    Bop(_, _, _) => "Bop"
    If(_, _, _) => "If"
    LetDef(_, _) => "LetDef"
    Module(_, _) => "Module"
    Unit => "Unit"
    Unbound(_) => "Unbound"
    Error(_) => "Error"
    Hole(_) => "Hole"
  }
}

///|
fn lambda_label(term : @ast.Term) -> String {
  match term {
    Int(n) => n.to_string()
    Var(name) => name
    Lam(param, _) => "(" + param + ") =>"
    App(_, _) => "App"
    Bop(op, _, _) => @debug.to_string(op)
    If(_, _, _) => "if"
    LetDef(name, _) => "let " + name
    Module(defs, _) => {
      let names = defs.iter().map(fn(d) { d.0 }).collect()
      "module [" + names.join(", ") + "]"
    }
    Unit => "()"
    Unbound(name) => "?" + name
    Error(msg) => "Error: " + msg
    Hole(_) => "_"
  }
}

///|
fn lambda_placeholder(term : @ast.Term) -> String {
  match term {
    Int(_) => "0"
    Var(_) => "x"
    Lam(_, _) => "(x) => x"
    App(_, _) => "f x"
    Bop(Plus, _, _) => "0 + 0"
    Bop(Minus, _, _) => "0 - 0"
    If(_, _, _) => "if 0 then 0 else 0"
    LetDef(_, _) => "let x = 0"
    Module(_, _) => "let x = 0"
    Unit => "{}"
    Unbound(_) => "x"
    Error(_) => "?"
    Hole(_) => "_"
  }
}

///|
/// How generic projection code reads, labels, and renders `Term` nodes.
pub let lambda_ops : @core.ProjKindOps[@ast.Term] = @core.ProjKindOps(
  same_kind=lambda_same_kind,
  kind_tag=lambda_kind_tag,
  label=lambda_label,
  placeholder=lambda_placeholder,
  unparse=@ast.print_term,
  is_error=term => term is Error(_),
)
