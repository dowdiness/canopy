// Tests for UserIntent JSON serialization and deserialization (round-trip).

///|
test "UserIntent::TextEdit to_json" {
  let intent = @protocol.UserIntent::TextEdit(from=1, to=5, insert="a")
  let s = ToJson::to_json(intent).stringify()
  inspect(
    s,
    content="{\"type\":\"TextEdit\",\"from\":1,\"to\":5,\"insert\":\"a\"}",
  )
}

///|
test "UserIntent::TextEdit round-trip" {
  let intent = @protocol.UserIntent::TextEdit(from=1, to=5, insert="a")
  let json = ToJson::to_json(intent)
  let decoded : @protocol.UserIntent = @json.from_json(json)
  assert_eq(intent, decoded)
}

///|
test "UserIntent::StructuralEdit to_json" {
  let params : Map[String, String] = Map([])
  params["var_name"] = "x"
  let intent = @protocol.UserIntent::StructuralEdit(
    node_id=@core.NodeId::from_int(42),
    op="WrapInLambda",
    params~,
  )
  let s = ToJson::to_json(intent).stringify()
  assert_true(s.contains("\"type\":\"StructuralEdit\""))
  assert_true(s.contains("\"node_id\":42"))
  assert_true(s.contains("\"op\":\"WrapInLambda\""))
  assert_true(s.contains("\"var_name\":\"x\""))
}

///|
test "UserIntent::StructuralEdit round-trip" {
  let params : Map[String, String] = Map([])
  params["var_name"] = "y"
  let intent = @protocol.UserIntent::StructuralEdit(
    node_id=@core.NodeId::from_int(7),
    op="Delete",
    params~,
  )
  let json = ToJson::to_json(intent)
  let decoded : @protocol.UserIntent = @json.from_json(json)
  assert_eq(intent, decoded)
}

///|
test "UserIntent::StructuralEdit round-trip with empty params" {
  let intent = @protocol.UserIntent::StructuralEdit(
    node_id=@core.NodeId::from_int(7),
    op="Delete",
    params=Map([]),
  )
  let json = ToJson::to_json(intent)
  let decoded : @protocol.UserIntent = @json.from_json(json)
  assert_eq(intent, decoded)
}

///|
test "UserIntent::SelectNode round-trip" {
  let intent = @protocol.UserIntent::SelectNode(
    node_id=@core.NodeId::from_int(99),
  )
  let json = ToJson::to_json(intent)
  let decoded : @protocol.UserIntent = @json.from_json(json)
  assert_eq(intent, decoded)
}

///|
test "UserIntent::SetPmCursor to_json" {
  let intent = @protocol.UserIntent::SetPmCursor(pm_tree_position=42)
  let s = ToJson::to_json(intent).stringify()
  inspect(s, content="{\"type\":\"SetPmCursor\",\"pm_tree_position\":42}")
}

///|
test "UserIntent::SetPmCursor round-trip" {
  let intent = @protocol.UserIntent::SetPmCursor(pm_tree_position=42)
  let json = ToJson::to_json(intent)
  let decoded : @protocol.UserIntent = @json.from_json(json)
  assert_eq(intent, decoded)
}

///|
test "UserIntent::SetDocCursor to_json" {
  let intent = @protocol.UserIntent::SetDocCursor(doc_code_unit_offset=42)
  let s = ToJson::to_json(intent).stringify()
  inspect(s, content="{\"type\":\"SetDocCursor\",\"doc_code_unit_offset\":42}")
}

///|
test "UserIntent::SetDocCursor round-trip" {
  let intent = @protocol.UserIntent::SetDocCursor(doc_code_unit_offset=42)
  let json = ToJson::to_json(intent)
  let decoded : @protocol.UserIntent = @json.from_json(json)
  assert_eq(intent, decoded)
}

///|
test "UserIntent::Undo to_json" {
  let intent = @protocol.UserIntent::Undo
  let s = ToJson::to_json(intent).stringify()
  inspect(s, content="{\"type\":\"Undo\"}")
}

///|
test "UserIntent::Undo round-trip" {
  let intent = @protocol.UserIntent::Undo
  let json = ToJson::to_json(intent)
  let decoded : @protocol.UserIntent = @json.from_json(json)
  assert_eq(intent, decoded)
}

///|
test "UserIntent::Redo round-trip" {
  let intent = @protocol.UserIntent::Redo
  let json = ToJson::to_json(intent)
  let decoded : @protocol.UserIntent = @json.from_json(json)
  assert_eq(intent, decoded)
}

///|
test "UserIntent::CommitEdit round-trip" {
  let intent = @protocol.UserIntent::CommitEdit(
    node_id=@core.NodeId::from_int(5),
    value="new_name",
  )
  let json = ToJson::to_json(intent)
  let decoded : @protocol.UserIntent = @json.from_json(json)
  assert_eq(intent, decoded)
}

///|
test "UserIntent::ApplyDiagnosticFix round-trip" {
  let intent = @protocol.UserIntent::ApplyDiagnosticFix(
    snapshot_id=7,
    diagnostic_id=2,
    fix_id=1,
  )
  inspect(
    ToJson::to_json(intent).stringify(),
    content="{\"type\":\"ApplyDiagnosticFix\",\"snapshot_id\":7,\"diagnostic_id\":2,\"fix_id\":1}",
  )
  let decoded : @protocol.UserIntent = @json.from_json(ToJson::to_json(intent))
  assert_eq(intent, decoded)
}

///|
test "UserIntent::ApplyDiagnosticFix rejects malformed IDs" {
  let malformed = [
    "{\"type\":\"ApplyDiagnosticFix\",\"snapshot_id\":7,\"diagnostic_id\":2}", "{\"type\":\"ApplyDiagnosticFix\",\"snapshot_id\":7,\"diagnostic_id\":\"2\",\"fix_id\":1}",
    "{\"type\":\"ApplyDiagnosticFix\",\"snapshot_id\":7.5,\"diagnostic_id\":2,\"fix_id\":1}",
    "{\"type\":\"ApplyDiagnosticFix\",\"snapshot_id\":-1,\"diagnostic_id\":2,\"fix_id\":1}",
    "{\"type\":\"ApplyDiagnosticFix\",\"snapshot_id\":7,\"diagnostic_id\":-2,\"fix_id\":1}",
    "{\"type\":\"ApplyDiagnosticFix\",\"snapshot_id\":7,\"diagnostic_id\":2,\"fix_id\":-1}",
  ]
  malformed.each(encoded => {
    let result : Result[@protocol.UserIntent, _] = Ok(
      @json.from_json(@json.parse(encoded)),
    ) catch {
      error => Err(error)
    }
    assert_true(result is Err(_))
  })
}

///|
test "UserIntent from_json rejects unknown type" {
  let json = @json.parse("{\"type\": \"Unknown\"}")
  let result : Result[@protocol.UserIntent, _] = Ok(@json.from_json(json)) catch {
    e => Err(e)
  }
  assert_true(result is Err(_))
}

///|
test "UserIntent from_json rejects non-object" {
  let json = Json::array([])
  let result : Result[@protocol.UserIntent, _] = Ok(@json.from_json(json)) catch {
    e => Err(e)
  }
  assert_true(result is Err(_))
}

///|
test "UserIntent from_json parses cursor-specific offsets" {
  let pm_json = @json.parse(
    "{\"type\":\"SetPmCursor\",\"pm_tree_position\":10}",
  )
  let pm_decoded : @protocol.UserIntent = @json.from_json(pm_json)
  assert_eq(pm_decoded, @protocol.UserIntent::SetPmCursor(pm_tree_position=10))
  let doc_json = @json.parse(
    "{\"type\":\"SetDocCursor\",\"doc_code_unit_offset\":10}",
  )
  let doc_decoded : @protocol.UserIntent = @json.from_json(doc_json)
  assert_eq(
    doc_decoded,
    @protocol.UserIntent::SetDocCursor(doc_code_unit_offset=10),
  )
}
