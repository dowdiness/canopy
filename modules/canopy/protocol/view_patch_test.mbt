// Tests for ViewPatch, Decoration, and Diagnostic JSON serialization.

///|
test "Decoration to_json produces object-based JSON" {
  let dec = @protocol.Decoration(from=0, to=5, css_class="keyword")
  let s = ToJson::to_json(dec).stringify()
  inspect(
    s,
    content="{\"from\":0,\"to\":5,\"css_class\":\"keyword\",\"data\":null,\"widget\":false}",
  )
}

///|
test "Decoration with data and widget to_json" {
  let dec = @protocol.Decoration(
    from=10,
    to=15,
    css_class="peer-cursor",
    data="Alice",
    widget=true,
  )
  let s = ToJson::to_json(dec).stringify()
  assert_true(s.contains("\"data\":\"Alice\""))
  assert_true(s.contains("\"widget\":true"))
  assert_true(s.contains("\"css_class\":\"peer-cursor\""))
}

///|
test "Diagnostic to_json always includes nullable code" {
  let without_code = @protocol.Diagnostic(
    from=0,
    to=3,
    severity=@protocol.SevError,
    message="unbound var",
  )
  inspect(
    ToJson::to_json(without_code).stringify(),
    content="{\"from\":0,\"to\":3,\"severity\":\"error\",\"message\":\"unbound var\",\"code\":null,\"snapshot_id\":null,\"diagnostic_id\":null,\"fixes\":[]}",
  )
  let with_code = @protocol.Diagnostic(
    from=3,
    to=3,
    severity=@protocol.SevHint,
    message="expected else",
    code="parse.expected-else",
  )
  inspect(
    ToJson::to_json(with_code).stringify(),
    content="{\"from\":3,\"to\":3,\"severity\":\"hint\",\"message\":\"expected else\",\"code\":\"parse.expected-else\",\"snapshot_id\":null,\"diagnostic_id\":null,\"fixes\":[]}",
  )
}

///|
test "Diagnostic to_json includes opaque IDs and ordered fix summaries" {
  let diagnostic = @protocol.Diagnostic(
    from=11,
    to=11,
    severity=@protocol.SevError,
    message="missing else",
    code="loom.lambda.expected_else",
    snapshot_id=7,
    diagnostic_id=2,
    fixes=[
      @protocol.DiagnosticFixSummary(
        id=0,
        title="Insert missing else branch",
        applicability="always",
      ),
      @protocol.DiagnosticFixSummary(
        id=1,
        title="Insert explicit fallback",
        applicability="maybe-incorrect",
      ),
    ],
  )
  inspect(
    ToJson::to_json(diagnostic).stringify(),
    content="{\"from\":11,\"to\":11,\"severity\":\"error\",\"message\":\"missing else\",\"code\":\"loom.lambda.expected_else\",\"snapshot_id\":7,\"diagnostic_id\":2,\"fixes\":[{\"id\":0,\"title\":\"Insert missing else branch\",\"applicability\":\"always\"},{\"id\":1,\"title\":\"Insert explicit fallback\",\"applicability\":\"maybe-incorrect\"}]}",
  )
}

///|
test "Diagnostic constructor defensively copies fix summaries" {
  let fixes = [
    @protocol.DiagnosticFixSummary(
      id=0,
      title="Insert missing else branch",
      applicability="always",
    ),
  ]
  let diagnostic = @protocol.Diagnostic(
    from=0,
    to=0,
    severity=@protocol.SevError,
    message="missing else",
    snapshot_id=1,
    diagnostic_id=0,
    fixes~,
  )
  fixes.clear()
  inspect(diagnostic.fixes.length(), content="1")
}

///|
test "ViewPatch::TextChange to_json" {
  let patch = @protocol.ViewPatch::TextChange(from=1, to=5, insert="hello")
  let s = ToJson::to_json(patch).stringify()
  assert_true(s.contains("\"type\":\"TextChange\""))
  assert_true(s.contains("\"from\":1"))
  assert_true(s.contains("\"to\":5"))
  assert_true(s.contains("\"insert\":\"hello\""))
}

///|
test "ViewPatch::ReplaceNode to_json" {
  let node = @protocol.ViewNode(
    id=@core.NodeId::from_int(42),
    kind_tag="Var",
    label="x",
    text_range=(0, 1),
  )
  let patch = @protocol.ViewPatch::ReplaceNode(
    node_id=@core.NodeId::from_int(42),
    node~,
  )
  let s = ToJson::to_json(patch).stringify()
  assert_true(s.contains("\"type\":\"ReplaceNode\""))
  assert_true(s.contains("\"node_id\":42"))
  assert_true(s.contains("\"kind_tag\":\"Var\""))
}

///|
test "ViewPatch::InsertChild to_json" {
  let child = @protocol.ViewNode(
    id=@core.NodeId::from_int(10),
    kind_tag="Int",
    label="5",
    text_range=(3, 4),
  )
  let patch = @protocol.ViewPatch::InsertChild(
    parent_id=@core.NodeId::from_int(1),
    index=2,
    child~,
  )
  let s = ToJson::to_json(patch).stringify()
  assert_true(s.contains("\"type\":\"InsertChild\""))
  assert_true(s.contains("\"parent_id\":1"))
  assert_true(s.contains("\"index\":2"))
}

///|
test "ViewPatch::RemoveChild to_json" {
  let patch = @protocol.ViewPatch::RemoveChild(
    parent_id=@core.NodeId::from_int(1),
    index=0,
    child_id=@core.NodeId::from_int(5),
  )
  let s = ToJson::to_json(patch).stringify()
  assert_true(s.contains("\"type\":\"RemoveChild\""))
  assert_true(s.contains("\"parent_id\":1"))
  assert_true(s.contains("\"index\":0"))
  assert_true(s.contains("\"child_id\":5"))
}

///|
test "ViewPatch::UpdateNode to_json with text" {
  let patch = @protocol.ViewPatch::UpdateNode(
    node_id=@core.NodeId::from_int(7),
    label="42",
    css_class="Int",
    text=Some("42"),
  )
  let s = ToJson::to_json(patch).stringify()
  assert_true(s.contains("\"type\":\"UpdateNode\""))
  assert_true(s.contains("\"node_id\":7"))
  assert_true(s.contains("\"label\":\"42\""))
  assert_true(s.contains("\"text\":\"42\""))
}

///|
test "ViewPatch::UpdateNode to_json without text" {
  let patch = @protocol.ViewPatch::UpdateNode(
    node_id=@core.NodeId::from_int(7),
    label="x",
    css_class="Var",
    text=None,
  )
  let s = ToJson::to_json(patch).stringify()
  assert_true(s.contains("\"text\":null"))
}

///|
test "ViewPatch::SetDecorations to_json" {
  let decs = [
    @protocol.Decoration(from=0, to=3, css_class="keyword"),
    @protocol.Decoration(from=4, to=5, css_class="ident"),
  ]
  let patch = @protocol.ViewPatch::SetDecorations(decorations=decs)
  let s = ToJson::to_json(patch).stringify()
  assert_true(s.contains("\"type\":\"SetDecorations\""))
  assert_true(s.contains("\"decorations\":["))
  assert_true(s.contains("\"keyword\""))
  assert_true(s.contains("\"ident\""))
}

///|
test "ViewPatch::SetDiagnostics to_json" {
  let diags = [
    @protocol.Diagnostic(
      from=0,
      to=3,
      severity=@protocol.SevError,
      message="bad",
    ),
  ]
  let patch = @protocol.ViewPatch::SetDiagnostics(diagnostics=diags)
  let s = ToJson::to_json(patch).stringify()
  assert_true(s.contains("\"type\":\"SetDiagnostics\""))
  assert_true(s.contains("\"diagnostics\":["))
  assert_true(s.contains("\"severity\":\"error\""))
}

///|
test "ViewPatch::SetSelection to_json" {
  let patch = @protocol.ViewPatch::SetSelection(anchor=5, head=10)
  let s = ToJson::to_json(patch).stringify()
  inspect(s, content="{\"type\":\"SetSelection\",\"anchor\":5,\"head\":10}")
}

///|
test "ViewPatch::SelectNode to_json" {
  let patch = @protocol.ViewPatch::SelectNode(
    node_id=@core.NodeId::from_int(99),
  )
  let s = ToJson::to_json(patch).stringify()
  inspect(s, content="{\"type\":\"SelectNode\",\"node_id\":99}")
}

///|
test "ViewPatch::FullTree to_json with node" {
  let root = @protocol.ViewNode(
    id=@core.NodeId::from_int(1),
    kind_tag="Module",
    label="module",
    text_range=(0, 10),
  )
  let patch = @protocol.ViewPatch::FullTree(root=Some(root))
  let s = ToJson::to_json(patch).stringify()
  assert_true(s.contains("\"type\":\"FullTree\""))
  assert_true(s.contains("\"root\":{"))
}

///|
test "ViewPatch::FullTree to_json with null root" {
  let patch = @protocol.ViewPatch::FullTree(root=None)
  let s = ToJson::to_json(patch).stringify()
  inspect(s, content="{\"type\":\"FullTree\",\"root\":null}")
}
