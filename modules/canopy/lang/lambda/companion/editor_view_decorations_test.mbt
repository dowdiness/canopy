// Lambda view tests for the lambda editor, moved here from
// editor/view_updater_test.mbt as part of the editor-neutral-test-grammar
// work (#599):
//   - semantic-binder / semantic-bound decorations come from lambda's
//     LanguageCapabilities;
//   - empty source now follows the generic projection memo path and yields a
//     Unit projection rather than Lambda's former flat-memo `None` special case.

///|
test "get_view_tree returns Unit for empty editor" {
  let editor = (try! @companion.new_lambda_editor("test")).0
  let tree = editor.get_view_tree()
  guard tree is Some(node) else { fail("expected Unit projection") }
  inspect(node.kind_tag, content="Unit")
}

///|
test "FullTree emitted for empty editor then updated after text" {
  let editor = (try! @companion.new_lambda_editor("test")).0
  let state = @editor.ViewUpdateState::ViewUpdateState()
  let patches1 = state.compute_view_patches(editor)
  let full_tree_unit = patches1
    .iter()
    .any(fn(p) {
      match p {
        @protocol.ViewPatch::FullTree(root=Some(node)) =>
          node.kind_tag == "Unit"
        _ => false
      }
    })
  assert_true(full_tree_unit)
  editor.set_text("1")
  let patches2 = state.compute_view_patches(editor)
  let has_tree_update = patches2
    .iter()
    .any(fn(p) {
      match p {
        @protocol.ViewPatch::ReplaceNode(_)
        | @protocol.ViewPatch::UpdateNode(_) => true
        _ => false
      }
    })
  assert_true(has_tree_update)
}

///|
test "semantic decorations are emitted and stable" {
  let editor = (try! @companion.new_lambda_editor("test-semantic-decorations")).0
  editor.set_text("(x) => x")
  let state = @editor.ViewUpdateState::ViewUpdateState()
  let patches = state.compute_view_patches(editor)
  let has_semantic_decoration = patches
    .iter()
    .any(fn(p) {
      match p {
        @protocol.ViewPatch::SetDecorations(decorations~) =>
          decorations
          .iter()
          .any(fn(d) {
            d.css_class == "semantic-binder" || d.css_class == "semantic-bound"
          })
        _ => false
      }
    })
  assert_true(has_semantic_decoration)
  let unchanged = state.compute_view_patches(editor)
  let repeats_decorations = unchanged
    .iter()
    .any(fn(p) {
      match p {
        @protocol.ViewPatch::SetDecorations(_) => true
        _ => false
      }
    })
  inspect(repeats_decorations, content="false")
}

///|
test "analysis projection combines semantic and pattern decorations" {
  let (editor, companion) = try! @companion.new_lambda_editor(
    "test-analysis-projection",
  )
  editor.set_text("(x) => x")
  let source = editor.get_text()
  let snapshot = @facts.SourceSnapshot::SourceSnapshot(
    doc_id="test-analysis-projection",
    version=0,
    source~,
  )
  companion.set_pattern_analysis(
    @analysis.from_ast_grep_matches(
      [
        @analysis.AstGrepMatch::AstGrepMatch(
          byte_start=0,
          byte_end=1,
          pattern_id="fn-def",
        ),
      ],
      source,
      snapshot,
    ),
    snapshot,
  )
  let state = @editor.ViewUpdateState::ViewUpdateState()
  let patches = state.compute_view_patches(editor)
  let has_combined_decorations = patches
    .iter()
    .any(fn(p) {
      match p {
        @protocol.ViewPatch::SetDecorations(decorations~) =>
          decorations.iter().any(fn(d) { d.css_class == "semantic-binder" }) &&
          decorations
          .iter()
          .any(fn(d) { d.css_class == "analysis-match pattern-fn-def" })
        _ => false
      }
    })
  assert_true(has_combined_decorations)
}

///|
test "analysis projection drops stale pattern decorations but keeps semantic decorations" {
  let (editor, companion) = try! @companion.new_lambda_editor(
    "test-analysis-stale-keeps-semantic",
  )
  editor.set_text("(x) => x")
  let source = editor.get_text()
  let stale_snapshot = @facts.SourceSnapshot::SourceSnapshot(
    doc_id="test-analysis-stale-keeps-semantic",
    version=0,
    source~,
  )
  companion.set_pattern_analysis(
    @analysis.from_ast_grep_matches(
      [
        @analysis.AstGrepMatch::AstGrepMatch(
          byte_start=0,
          byte_end=1,
          pattern_id="fn-def",
        ),
      ],
      source,
      stale_snapshot,
    ),
    stale_snapshot,
  )
  let state = @editor.ViewUpdateState::ViewUpdateState()
  let _ = state.compute_view_patches(editor)
  editor.set_text("(x) => x ")
  let current_source = editor.get_text()
  companion.clear_stale_pattern_analysis(
    @facts.SourceSnapshot::SourceSnapshot(
      doc_id="test-analysis-stale-keeps-semantic",
      version=0,
      source=current_source,
    ),
  )
  let patches = state.compute_view_patches(editor)
  let has_semantic_without_pattern = patches
    .iter()
    .any(fn(p) {
      match p {
        @protocol.ViewPatch::SetDecorations(decorations~) =>
          decorations.iter().any(fn(d) { d.css_class == "semantic-binder" }) &&
          !decorations
          .iter()
          .any(fn(d) { d.css_class == "analysis-match pattern-fn-def" })
        _ => false
      }
    })
  assert_true(has_semantic_without_pattern)
}

///|
test "missing else projects an EOF point diagnostic" {
  let editor = (try! @companion.new_lambda_editor(
      "test-missing-else-diagnostic",
    )).0
  editor.set_text("if x then y")
  let patches = @editor.ViewUpdateState::ViewUpdateState().compute_view_patches(
    editor,
  )
  let patch = patches
    .iter()
    .find_first(patch => patch is @protocol.ViewPatch::SetDiagnostics(_))
    .unwrap()
  guard patch is @protocol.ViewPatch::SetDiagnostics(diagnostics~) else {
    fail("expected SetDiagnostics")
  }
  let diagnostic = diagnostics
    .iter()
    .find_first(diagnostic => diagnostic.message.contains("else"))
    .unwrap()
  inspect(diagnostic.from, content="11")
  inspect(diagnostic.to, content="11")
  @debug.assert_eq(diagnostic.severity, @protocol.SevError)
  assert_eq(diagnostic.code, Some("loom.lambda.expected_else"))
}

///|
test "lexer diagnostic preserves its source range" {
  let editor = (try! @companion.new_lambda_editor("test-coded-lexer-diagnostic")).0
  editor.set_text("@")
  let patches = @editor.ViewUpdateState::ViewUpdateState().compute_view_patches(
    editor,
  )
  let patch = patches
    .iter()
    .find_first(patch => patch is @protocol.ViewPatch::SetDiagnostics(_))
    .unwrap()
  guard patch is @protocol.ViewPatch::SetDiagnostics(diagnostics~) else {
    fail("expected SetDiagnostics")
  }
  let diagnostic = diagnostics
    .iter()
    .find_first(diagnostic => {
      diagnostic.message.contains("unexpected character")
    })
    .unwrap()
  inspect(diagnostic.from, content="0")
  inspect(diagnostic.to, content="1")
  @debug.assert_eq(diagnostic.severity, @protocol.SevError)
  assert_eq(diagnostic.code, None)
}

///|
test "unresolved reference publishes the neutral semantic warning" {
  let editor = (try! @companion.new_lambda_editor("test-semantic-diagnostic")).0
  editor.set_text("(x) => y")
  let patches = @editor.ViewUpdateState::ViewUpdateState().compute_view_patches(
    editor,
  )
  let patch = patches
    .iter()
    .find_first(patch => patch is @protocol.ViewPatch::SetDiagnostics(_))
    .unwrap()
  guard patch is @protocol.ViewPatch::SetDiagnostics(diagnostics~) else {
    fail("expected SetDiagnostics")
  }
  let semantic = diagnostics
    .iter()
    .find_first(diagnostic => {
      diagnostic.code == Some("lambda.unresolved_reference")
    })
    .unwrap()
  inspect(semantic.from, content="7")
  inspect(semantic.to, content="8")
  @debug.assert_eq(semantic.severity, @protocol.SevWarning)
  inspect(semantic.message.contains("Free variable 'y'"), content="true")
  inspect(semantic.message.contains("searched lexical scope"), content="true")
}

///|
test "parser and semantic diagnostics coexist in one current-source patch" {
  let editor = (try! @companion.new_lambda_editor(
      "test-parser-semantic-coexist",
    )).0
  editor.set_text("if x then y")
  let patches = @editor.ViewUpdateState::ViewUpdateState().compute_view_patches(
    editor,
  )
  let patch = patches
    .iter()
    .find_first(patch => patch is @protocol.ViewPatch::SetDiagnostics(_))
    .unwrap()
  guard patch is @protocol.ViewPatch::SetDiagnostics(diagnostics~) else {
    fail("expected SetDiagnostics")
  }
  inspect(
    diagnostics.iter().any(diagnostic => diagnostic.message.contains("else")),
    content="true",
  )
  inspect(
    diagnostics
    .iter()
    .any(diagnostic => diagnostic.code == Some("lambda.unresolved_reference")),
    content="true",
  )
}

///|
test "binding an unresolved reference clears its semantic warning" {
  let editor = (try! @companion.new_lambda_editor(
      "test-semantic-diagnostic-clear",
    )).0
  let state = @editor.ViewUpdateState::ViewUpdateState()
  editor.set_text("(x) => y")
  let _ = state.compute_view_patches(editor)
  editor.set_text("(x) => x")
  let patches = state.compute_view_patches(editor)
  inspect(
    patches
    .iter()
    .any(patch => {
      match patch {
        @protocol.ViewPatch::SetDiagnostics(diagnostics~) =>
          diagnostics.is_empty()
        _ => false
      }
    }),
    content="true",
  )
}
