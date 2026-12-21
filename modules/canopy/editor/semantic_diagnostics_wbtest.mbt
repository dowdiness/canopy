///|
fn semantic_merge_test_set(message : String) -> @loom.DiagnosticSet {
  @loom.DiagnosticSet([
    @diagnostic.Diagnostic(
      origin=@diagnostic.DiagnosticOrigin(message),
      severity=@diagnostic.DiagnosticSeverity::Error,
      message~,
    ),
  ])
}

///|
test "semantic diagnostics merge only equal source snapshots in producer order" {
  let parser = semantic_merge_test_set("parser")
  let semantic = semantic_merge_test_set("semantic")
  let merged = merge_current_diagnostics(
    "current",
    "current",
    parser,
    Some(("current", semantic)),
  )
  debug_inspect(
    merged.iter().map(diagnostic => diagnostic.message).collect(),
    content="[\"parser\", \"semantic\"]",
  )
}

///|
test "semantic diagnostics source mismatch keeps only current parser diagnostics" {
  let merged = merge_current_diagnostics(
    "current",
    "current",
    semantic_merge_test_set("parser"),
    Some(("stale", semantic_merge_test_set("semantic"))),
  )
  debug_inspect(
    merged.iter().map(diagnostic => diagnostic.message).collect(),
    content="[\"parser\"]",
  )
}

///|
test "stale parser snapshot publishes no diagnostics" {
  let merged = merge_current_diagnostics(
    "current",
    "stale",
    semantic_merge_test_set("parser"),
    Some(("current", semantic_merge_test_set("semantic"))),
  )
  inspect(merged.length(), content="0")
}
