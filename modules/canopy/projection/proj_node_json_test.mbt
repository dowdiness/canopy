///|
let projection_json_test_source : @loomcore.SourceId = @loomcore.SourceId(
  "canopy-test:projection-json",
)

///|
test "ProjNode JSON export for simple expression" {
  let (proj, _) = @lambda_proj.parse_to_proj_node(
    projection_json_test_source, "42",
  )
  inspect(
    ToJson::to_json(proj).stringify(),
    content=(
      #|{"node_id":0,"kind":["Int",42],"children":[],"start":0,"end":2}
    ),
  )
}

///|
test "ProjNode JSON export for lambda" {
  let (proj, _) = @lambda_proj.parse_to_proj_node(
    projection_json_test_source, "(x) => x",
  )
  inspect(
    ToJson::to_json(proj).stringify(),
    content=(
      #|{"node_id":1,"kind":["Lam","x",["Var","x"]],"children":[{"node_id":0,"kind":["Var","x"],"children":[],"start":6,"end":8}],"start":0,"end":8}
    ),
  )
}

///|
test "ProjNode JSON export for application" {
  let (proj, _) = @lambda_proj.parse_to_proj_node(
    projection_json_test_source, "f x",
  )
  inspect(
    ToJson::to_json(proj).stringify(),
    content=(
      #|{"node_id":2,"kind":["App",["Var","f"],["Var","x"]],"children":[{"node_id":0,"kind":["Var","f"],"children":[],"start":0,"end":1},{"node_id":1,"kind":["Var","x"],"children":[],"start":1,"end":3}],"start":0,"end":3}
    ),
  )
}

///|
test "ProjNode JSON export for binary op" {
  let (proj, _) = @lambda_proj.parse_to_proj_node(
    projection_json_test_source, "1 + 2",
  )
  inspect(
    ToJson::to_json(proj).stringify(),
    content=(
      #|{"node_id":2,"kind":["Bop","Plus",["Int",1],["Int",2]],"children":[{"node_id":0,"kind":["Int",1],"children":[],"start":0,"end":1},{"node_id":1,"kind":["Int",2],"children":[],"start":3,"end":5}],"start":0,"end":5}
    ),
  )
}

///|
test "ProjNode JSON export for module" {
  let (proj, _) = @lambda_proj.parse_to_proj_node(
    projection_json_test_source, "let x = 1\nx",
  )
  inspect(
    ToJson::to_json(proj).stringify(),
    content=(
      #|{"node_id":3,"kind":["Module",[["x",["Int",1]]],["Var","x"]],"children":[{"node_id":1,"kind":["LetDef","x",["Int",1]],"children":[{"node_id":0,"kind":["Int",1],"children":[],"start":7,"end":9}],"start":0,"end":9},{"node_id":2,"kind":["Var","x"],"children":[],"start":10,"end":11}],"start":0,"end":11}
    ),
  )
}

///|
test "SourceMap JSON export" {
  let (proj, _) = @lambda_proj.parse_to_proj_node(
    projection_json_test_source, "1 + 2",
  )
  let sm = @core.SourceMap::from_ast(proj)
  inspect(
    ToJson::to_json(sm).stringify(),
    content=(
      #|[{"node_id":2,"start":0,"end":5},{"node_id":0,"start":0,"end":1},{"node_id":1,"start":3,"end":5}]
    ),
  )
}
