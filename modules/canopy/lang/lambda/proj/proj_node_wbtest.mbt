///|
test "syntax_to_proj_node: block expression with def and body" {
  let (proj, errors) = parse_to_proj_node(
    @diagnostic.SourceId("canopy-test:lambda-proj-block"),
    "{ let x = 1; x }",
  )
  inspect(errors.is_empty(), content="true")
  inspect(
    proj.kind,
    content=(
      #|Module(<ReadOnlyArray: [("x", Int(1))]>, Var("x"))
    ),
  )
  inspect(proj.children.length(), content="2")
  inspect(proj.children[0].kind, content="LetDef(\"x\", Int(1))")
  inspect(proj.children[0].children.length(), content="1")
  inspect(proj.children[0].children[0].kind, content="Int(1)")
}

///|
test "syntax_to_proj_node: hole literal" {
  let (proj, errors) = parse_to_proj_node(
    @diagnostic.SourceId("canopy-test:lambda-proj-hole"),
    "_",
  )
  inspect(errors.is_empty(), content="true")
  inspect(proj.kind, content="Hole(0)")
}

///|
test "lambda_ops matches Loom 277544f projection traits" {
  let cases : Array[(@ast.Term, String, String)] = [
    (Int(7), "Int", "0"),
    (Var("y"), "Var", "x"),
    (Lam("y", Var("y")), "Lam", "(x) => x"),
    (App(Var("g"), Int(3)), "App", "f x"),
    (Bop(Plus, Int(1), Int(2)), "Bop", "0 + 0"),
    (Bop(Minus, Int(1), Int(2)), "Bop", "0 - 0"),
    (If(Int(1), Int(2), Int(3)), "If", "if 0 then 0 else 0"),
    (LetDef("a", Int(1)), "LetDef", "let x = 0"),
    (Module([("a", Int(1))], Var("a")), "Module", "let x = 0"),
    (Unit, "Unit", "()"),
    (Unbound("foo"), "Unbound", "x"),
    (Error("oops"), "Error", "?"),
    (Hole(42), "Hole", "_"),
  ]
  for case in cases {
    let (term, expected_tag, expected_placeholder) = case
    inspect((lambda_ops.kind_tag)(term), content=expected_tag)
    inspect((lambda_ops.placeholder)(term), content=expected_placeholder)
    assert_true((lambda_ops.same_kind)(term, term))
  }
  assert_false((lambda_ops.same_kind)(Int(1), Var("x")))
  inspect((lambda_ops.label)(Lam("y", Var("y"))), content="(y) =>")
  inspect(
    (lambda_ops.label)(Module([("a", Int(1)), ("b", Int(2))], Var("a"))),
    content="module [a, b]",
  )
  inspect((lambda_ops.label)(Unbound("z")), content="?z")
  inspect((lambda_ops.label)(Hole(0)), content="_")
  inspect((lambda_ops.unparse)(Bop(Plus, Int(1), Int(2))), content="1 + 2")
}
