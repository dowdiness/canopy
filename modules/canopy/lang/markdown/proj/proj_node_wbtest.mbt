///| Whitebox tests for Markdown projection.

///|
let markdown_projection_test_source : @diagnostic.SourceId = @diagnostic.SourceId(
  "canopy-test:markdown-projection",
)

///|
test "projection: empty document" {
  let (proj, errors) = parse_to_proj_node(markdown_projection_test_source, "")
  inspect(errors.length(), content="0")
  inspect(proj.children.length(), content="0")
}

///|
test "projection: single paragraph" {
  let (proj, _) = parse_to_proj_node(
    markdown_projection_test_source, "Hello world",
  )
  inspect(proj.children.length(), content="1")
}

///|
test "projection: heading levels" {
  let (proj, _) = parse_to_proj_node(
    markdown_projection_test_source, "# H1\n\n## H2\n\n### H3",
  )
  inspect(proj.children.length(), content="3")
}

/// Block quotes keep their existing flattened paragraph payload as an aligned
/// leaf. Nested headings under unsupported containers are intentionally omitted
/// with their semantic/syntax descendants; direct document headings stay
/// editable and retain their own source range.

///|
fn assert_paragraph_text(
  node : @markdown.Node,
  expected : String,
) -> Unit raise {
  guard node.view() is @markdown.View::Paragraph else {
    fail("expected Paragraph")
  }
  assert_eq(plain_inline_text(node.children()[:]), expected)
}

///|
fn assert_heading_text(
  node : @markdown.Node,
  expected_depth : Int32,
  expected_text : String,
) -> Unit raise {
  guard node.view() is @markdown.View::Heading(depth~) else {
    fail("expected Heading")
  }
  assert_eq(depth, expected_depth)
  assert_eq(plain_inline_text(node.children()[:]), expected_text)
}

///|
fn assert_quote_text(node : @markdown.Node, expected : String) -> Unit raise {
  guard node.view() is @markdown.View::BlockQuote else {
    fail("expected BlockQuote")
  }
  assert_eq(node.children().length(), 1)
  assert_paragraph_text(node.children()[0], expected)
}

///|
test "projection: block quote before heading preserves payload alignment" {
  let source = "> quoted\n\n# Heading\n"
  let (proj, errors) = parse_to_proj_node(
    markdown_projection_test_source, source,
  )
  inspect(errors.length(), content="0")
  match proj.children {
    [quote, heading] => {
      assert_quote_text(quote.kind, "quoted")
      assert_heading_text(heading.kind, 1, "Heading")
      inspect(quote.start, content="0")
      inspect(quote.end, content="9")
      inspect(heading.start, content="10")
    }
    _ => fail("expected aligned quote and heading projection children")
  }
}

///|
test "projection: heading before block quote preserves payload alignment" {
  let source = "# Heading\n\n> quoted\n"
  let (proj, errors) = parse_to_proj_node(
    markdown_projection_test_source, source,
  )
  inspect(errors.length(), content="0")
  match proj.children {
    [heading, quote] => {
      assert_heading_text(heading.kind, 1, "Heading")
      assert_quote_text(quote.kind, "quoted")
      inspect(heading.start, content="0")
      inspect(heading.end, content="10")
      inspect(quote.start, content="11")
    }
    _ => fail("expected aligned heading and quote projection children")
  }
}

///|
test "projection: block quote before and after setext heading stays aligned" {
  let before_source = "> quoted\n\nTitle\n---\n"
  let (before, before_errors) = parse_to_proj_node(
    markdown_projection_test_source, before_source,
  )
  assert_eq(before_errors.length(), 0)
  match before.children {
    [quote, heading] => {
      assert_quote_text(quote.kind, "quoted")
      assert_heading_text(heading.kind, 2, "Title")
    }
    _ => fail("expected quote and setext heading children")
  }
  let after_source = "Title\n---\n\n> quoted\n"
  let (after, after_errors) = parse_to_proj_node(
    markdown_projection_test_source, after_source,
  )
  assert_eq(after_errors.length(), 0)
  match after.children {
    [heading, quote] => {
      assert_heading_text(heading.kind, 2, "Title")
      assert_quote_text(quote.kind, "quoted")
    }
    _ => fail("expected setext heading and quote children")
  }
}

///|
test "projection: thematic break keeps neighboring heading alignment" {
  let source = "# Before\n\n---\n\n## After\n"
  let (proj, errors) = parse_to_proj_node(
    markdown_projection_test_source, source,
  )
  inspect(errors.length(), content="0")
  match proj.children {
    [before, thematic, after] => {
      assert_heading_text(before.kind, 1, "Before")
      assert_true(thematic.kind.view() is @markdown.View::ThematicBreak)
      assert_heading_text(after.kind, 2, "After")
      inspect(before.start, content="0")
      inspect(thematic.start, content="10")
      inspect(after.start, content="15")
    }
    _ => fail("expected aligned heading and thematic-break children")
  }
}

///|
test "projection: quote and heading terminators preserve alignment" {
  let cases : Array[(String, Int32)] = [
    ("> quoted\n\n# Heading\n", 10),
    ("> quoted\r\n\r\n# Heading", 12),
    ("> quoted\r\r# Heading", 10),
    ("> quoted\n\n# Heading", 10),
  ]
  for case in cases {
    let source = case.0
    let (proj, errors) = parse_to_proj_node(
      markdown_projection_test_source, source,
    )
    assert_eq(errors.length(), 0)
    match proj.children {
      [quote, heading] => {
        assert_quote_text(quote.kind, "quoted")
        assert_heading_text(heading.kind, 1, "Heading")
        assert_eq(heading.start, case.1)
      }
      _ => fail("expected aligned quote and heading projection children")
    }
  }
}

/// Nested headings under unsupported containers remain intentionally omitted:
/// the container's semantic payload and its direct CST node are the
/// only projected value, so no descendant can shift a later direct heading.

///|
test "projection: quoted nested heading is omitted without shifting direct heading" {
  let source = "> # Nested\n\n# Direct\n"
  let (proj, errors) = parse_to_proj_node(
    markdown_projection_test_source, source,
  )
  inspect(errors.length(), content="0")
  match proj.children {
    [quote, heading] => {
      assert_true(quote.kind.view() is @markdown.View::BlockQuote)
      assert_heading_text(quote.kind.children()[0], 1, "Nested")
      assert_heading_text(heading.kind, 1, "Direct")
      inspect(heading.start, content="12")
    }
    _ => fail("expected nested quote heading to stay omitted")
  }
}

///|
test "projection: listed nested heading is omitted without shifting direct heading" {
  let source = "- item\n  # Nested\n\n# Direct\n"
  let (proj, errors) = parse_to_proj_node(
    markdown_projection_test_source, source,
  )
  inspect(errors.length(), content="0")
  match proj.children {
    [list, heading] => {
      assert_true(list.kind.view() is @markdown.View::UnorderedList(..))
      assert_true(
        list.kind.children()[0].view() is @markdown.View::ListItem(..),
      )
      assert_heading_text(heading.kind, 1, "Direct")
      inspect(heading.start, content="19")
    }
    _ => fail("expected nested list heading to stay omitted")
  }
}

///|
test "projection: ordered nested heading is omitted without shifting direct heading" {
  let source = "1. item\n   ## Nested\n\n# Direct\n"
  let (proj, errors) = parse_to_proj_node(
    markdown_projection_test_source, source,
  )
  inspect(errors.length(), content="0")
  match proj.children {
    [list, heading] => {
      assert_true(
        list.kind.view() is @markdown.View::OrderedList(marker=Some(_), ..),
      )
      assert_true(
        list.kind.children()[0].view()
        is @markdown.View::OrderedListItem(marker=Some(_), ..),
      )
      assert_heading_text(heading.kind, 1, "Direct")
      inspect(heading.start, content="22")
    }
    _ => fail("expected nested ordered heading to stay omitted")
  }
}

///|
test "projection: quoted setext heading is omitted without shifting direct heading" {
  let source = "> Nested\n> ---\n\n# Direct\n"
  let (proj, errors) = parse_to_proj_node(
    markdown_projection_test_source, source,
  )
  inspect(errors.length(), content="0")
  match proj.children {
    [quote, heading] => {
      assert_true(quote.kind.view() is @markdown.View::BlockQuote)
      assert_heading_text(quote.kind.children()[0], 2, "Nested")
      assert_heading_text(heading.kind, 1, "Direct")
      inspect(heading.start, content="16")
    }
    _ => fail("expected nested quote setext heading to stay omitted")
  }
}

///|
test "projection: listed setext heading is omitted without shifting direct heading" {
  let source = "- item\n  Nested\n  ---\n\n# Direct\n"
  let (proj, errors) = parse_to_proj_node(
    markdown_projection_test_source, source,
  )
  inspect(errors.length(), content="0")
  match proj.children {
    [list, heading] => {
      assert_true(list.kind.view() is @markdown.View::UnorderedList(..))
      assert_true(
        list.kind.children()[0].view() is @markdown.View::ListItem(..),
      )
      assert_heading_text(heading.kind, 1, "Direct")
      inspect(heading.start, content="23")
    }
    _ => fail("expected nested list setext heading to stay omitted")
  }
}

///|
test "source map: ATX heading separates marker and text" {
  let source = "## Title\n"
  let (proj, errors) = parse_to_proj_node(
    markdown_projection_test_source, source,
  )
  inspect(errors.length(), content="0")
  let source_map = @core.SourceMap::from_ast(proj)
  let (cst, diagnostics) = @md_cst.parse(
    markdown_projection_test_source, source,
  )
  inspect(diagnostics.length(), content="0")
  populate_token_spans(source_map, @seam.SyntaxNode(cst), proj)
  let heading = proj.children[0]
  match source_map.get_token_span(heading.id(), "marker") {
    Some(span) => inspect(source[span.start:span.end].to_owned(), content="## ")
    None => fail("expected ATX heading marker span")
  }
  match source_map.get_token_span(heading.id(), "text") {
    Some(span) =>
      inspect(source[span.start:span.end].to_owned(), content="Title")
    None => fail("expected ATX heading text span")
  }
}

///|
test "source map: top-level list items separate marker and payload" {
  let source = "- one\n\n7) two\n"
  let (proj, errors) = parse_to_proj_node(
    markdown_projection_test_source, source,
  )
  inspect(errors.length(), content="0")
  let source_map = @core.SourceMap::from_ast(proj)
  let (cst, diagnostics) = @md_cst.parse(
    markdown_projection_test_source, source,
  )
  inspect(diagnostics.length(), content="0")
  populate_token_spans(source_map, @seam.SyntaxNode(cst), proj)
  let unordered = proj.children[0].children[0]
  let ordered = proj.children[1].children[0]
  match source_map.get_token_span(unordered.id(), "marker") {
    Some(span) => assert_eq(source[span.start:span.end].to_owned(), "- ")
    None => fail("expected unordered marker span")
  }
  match source_map.get_token_span(unordered.id(), "text") {
    Some(span) => assert_eq(source[span.start:span.end].to_owned(), "one")
    None => fail("expected unordered text span")
  }
  match source_map.get_token_span(ordered.id(), "marker") {
    Some(span) => assert_eq(source[span.start:span.end].to_owned(), "7) ")
    None => fail("expected ordered marker span")
  }
  match source_map.get_token_span(ordered.id(), "text") {
    Some(span) => assert_eq(source[span.start:span.end].to_owned(), "two")
    None => fail("expected ordered text span")
  }
}

///|
test "source map: fenced code spans preserve all line terminators" {
  let cases : Array[(String, (Int32, Int32), (Int32, Int32), (Int32, Int32))] = [
    ("```js\nline\n```\n", (6, 10), (11, 15), (0, 5)),
    ("```js\r\nline\r\n```\r\n", (7, 11), (13, 18), (0, 5)),
    ("```js\rline\r```\r", (6, 10), (11, 15), (0, 5)),
    ("```js\nline\n```", (6, 10), (11, 14), (0, 5)),
  ]
  for case in cases {
    let source = case.0
    let (proj, errors) = parse_to_proj_node(
      markdown_projection_test_source, source,
    )
    inspect(errors.length(), content="0")
    let source_map = @core.SourceMap::from_ast(proj)
    let (cst, diagnostics) = @md_cst.parse(
      markdown_projection_test_source, source,
    )
    inspect(diagnostics.length(), content="0")
    populate_token_spans(source_map, @seam.SyntaxNode(cst), proj)
    let code = proj.children[0]
    match source_map.get_token_span(code.id(), "code") {
      Some(span) => assert_eq((span.start, span.end), case.1)
      None => fail("expected fenced code span")
    }
    match source_map.get_token_span(code.id(), "fence_close") {
      Some(span) => assert_eq((span.start, span.end), case.2)
      None => fail("expected closing fence span")
    }
    match source_map.get_token_span(code.id(), "fence_open") {
      Some(span) => assert_eq((span.start, span.end), case.3)
      None => fail("expected opening fence span")
    }
  }
}

///|
test "source map: empty fenced code spans retain zero-length payloads" {
  let cases : Array[(String, (Int32, Int32), (Int32, Int32), (Int32, Int32))] = [
    ("```\n```\n", (4, 4), (4, 8), (0, 3)),
    ("~~~\r\n~~~\r\n", (5, 5), (5, 10), (0, 3)),
    ("```\r```\r", (4, 4), (4, 8), (0, 3)),
    ("~~~\n~~~", (4, 4), (4, 7), (0, 3)),
  ]
  for case in cases {
    let source = case.0
    let (proj, errors) = parse_to_proj_node(
      markdown_projection_test_source, source,
    )
    inspect(errors.length(), content="0")
    let source_map = @core.SourceMap::from_ast(proj)
    let (cst, diagnostics) = @md_cst.parse(
      markdown_projection_test_source, source,
    )
    inspect(diagnostics.length(), content="0")
    populate_token_spans(source_map, @seam.SyntaxNode(cst), proj)
    let code = proj.children[0]
    match source_map.get_token_span(code.id(), "code") {
      Some(span) => assert_eq((span.start, span.end), case.1)
      None => fail("expected zero-length fenced code span")
    }
    match source_map.get_token_span(code.id(), "fence_close") {
      Some(span) => assert_eq((span.start, span.end), case.2)
      None => fail("expected closing fence span")
    }
    match source_map.get_token_span(code.id(), "fence_open") {
      Some(span) => assert_eq((span.start, span.end), case.3)
      None => fail("expected opening fence span")
    }
  }
}

///|
test "source map: aligned block quote and heading keep matching ranges" {
  let source = "> quote\n\n# Heading\n"
  let (proj, errors) = parse_to_proj_node(
    markdown_projection_test_source, source,
  )
  inspect(errors.length(), content="0")
  let source_map = @core.SourceMap::from_ast(proj)
  let (cst, diagnostics) = @md_cst.parse(
    markdown_projection_test_source, source,
  )
  inspect(diagnostics.length(), content="0")
  populate_token_spans(source_map, @seam.SyntaxNode(cst), proj)
  let quote = proj.children[0]
  let heading = proj.children[1]
  match source_map.get(quote.id()) {
    Some(range) => {
      assert_eq(range.start, 0)
      assert_eq(range.end, 8)
    }
    None => fail("expected block quote range")
  }
  assert_true(source_map.get_token_span(quote.id(), "text") is None)
  assert_true(source_map.get_token_span(quote.id(), "code") is None)
  match source_map.get(heading.id()) {
    Some(range) => {
      assert_eq(range.start, 9)
      assert_eq(range.end, 19)
    }
    None => fail("expected heading range")
  }
  match source_map.get_token_span(heading.id(), "marker") {
    Some(span) => assert_eq(source[span.start:span.end].to_owned(), "# ")
    None => fail("expected heading marker span")
  }
  match source_map.get_token_span(heading.id(), "text") {
    Some(span) => assert_eq(source[span.start:span.end].to_owned(), "Heading")
    None => fail("expected heading text span")
  }
}

///|
test "source map: thematic break has no editable payload span" {
  let source = "# Before\n\n---\n\n## After\n"
  let (proj, errors) = parse_to_proj_node(
    markdown_projection_test_source, source,
  )
  inspect(errors.length(), content="0")
  let source_map = @core.SourceMap::from_ast(proj)
  let (cst, diagnostics) = @md_cst.parse(
    markdown_projection_test_source, source,
  )
  inspect(diagnostics.length(), content="0")
  populate_token_spans(source_map, @seam.SyntaxNode(cst), proj)
  let thematic = proj.children[1]
  assert_true(source_map.get_token_span(thematic.id(), "text") is None)
  assert_true(source_map.get_token_span(thematic.id(), "code") is None)
}

///|
test "source map: setext heading separates underline and text" {
  let source = "Title\n---\n"
  let (proj, errors) = parse_to_proj_node(
    markdown_projection_test_source, source,
  )
  inspect(errors.length(), content="0")
  let source_map = @core.SourceMap::from_ast(proj)
  let (cst, diagnostics) = @md_cst.parse(
    markdown_projection_test_source, source,
  )
  inspect(diagnostics.length(), content="0")
  populate_token_spans(source_map, @seam.SyntaxNode(cst), proj)
  let heading = proj.children[0]
  match source_map.get_token_span(heading.id(), "marker") {
    Some(span) => inspect(source[span.start:span.end].to_owned(), content="---")
    None => fail("expected setext heading underline span")
  }
  match source_map.get_token_span(heading.id(), "text") {
    Some(span) =>
      inspect(source[span.start:span.end].to_owned(), content="Title")
    None => fail("expected setext heading text span")
  }
}

///|
test "source map: multiline setext text excludes underline separator" {
  let source = "Foo\nbar\n---\n"
  let (proj, errors) = parse_to_proj_node(
    markdown_projection_test_source, source,
  )
  inspect(errors.length(), content="0")
  let source_map = @core.SourceMap::from_ast(proj)
  let (cst, diagnostics) = @md_cst.parse(
    markdown_projection_test_source, source,
  )
  inspect(diagnostics.length(), content="0")
  populate_token_spans(source_map, @seam.SyntaxNode(cst), proj)
  let heading = proj.children[0]
  match source_map.get_token_span(heading.id(), "text") {
    Some(span) =>
      inspect(source[span.start:span.end].to_owned(), content="Foo\nbar")
    None => fail("expected multiline setext heading text span")
  }
}

///|
test "source map: indented setext text excludes separator indentation" {
  let source = "Title\n   ---\n"
  let (proj, errors) = parse_to_proj_node(
    markdown_projection_test_source, source,
  )
  inspect(errors.length(), content="0")
  let source_map = @core.SourceMap::from_ast(proj)
  let (cst, diagnostics) = @md_cst.parse(
    markdown_projection_test_source, source,
  )
  inspect(diagnostics.length(), content="0")
  populate_token_spans(source_map, @seam.SyntaxNode(cst), proj)
  let heading = proj.children[0]
  match source_map.get_token_span(heading.id(), "text") {
    Some(span) =>
      inspect(source[span.start:span.end].to_owned(), content="Title")
    None => fail("expected indented setext heading text span")
  }
}

///|
test "projection: delimiter resolver preserves italic and bold payloads" {
  let (proj, errors) = parse_to_proj_node(
    markdown_projection_test_source, "_em_ and **strong**\n",
  )
  inspect(errors.length(), content="0")
  guard proj.children[0].kind.view() is @markdown.View::Paragraph else {
    fail("expected Paragraph")
  }
  match proj.children[0].kind.children()[:] {
    [em_node, sep_node, strong_node] => {
      assert_true(em_node.view() is @markdown.View::Emphasis)
      inspect(plain_inline_text(em_node.children()[:]), content="em")
      match sep_node.view() {
        @markdown.View::Text(value~) => inspect(value, content=" and ")
        _ => fail("expected separator text")
      }
      assert_true(strong_node.view() is @markdown.View::Strong)
      inspect(plain_inline_text(strong_node.children()[:]), content="strong")
    }
    _ => fail("expected italic and bold paragraph payloads")
  }
}

///|
test "projection: unordered list" {
  let (proj, _) = parse_to_proj_node(
    markdown_projection_test_source, "- first\n- second\n- third",
  )
  inspect(proj.children.length(), content="1")
  let list = proj.children[0]
  inspect(list.children.length(), content="3")
}

///|
test "projection: ordered list" {
  let (proj, _) = parse_to_proj_node(
    markdown_projection_test_source, "1. first\n2. second\n",
  )
  inspect(proj.children.length(), content="1")
  let list = proj.children[0]
  match list.kind.view() {
    @markdown.View::OrderedList(marker=Some(marker), ..) =>
      inspect(marker.text(), content="1.")
    _ => fail("expected ordered-list payload")
  }
  inspect(list.children.length(), content="2")
}

///|
test "source map: ordered list item text excludes marker" {
  let source = "1. first\n2. second\n"
  let (proj, _) = parse_to_proj_node(markdown_projection_test_source, source)
  let source_map = @core.SourceMap::from_ast(proj)
  let (cst, _) = @md_cst.parse(markdown_projection_test_source, source)
  populate_token_spans(source_map, @seam.SyntaxNode(cst), proj)
  let item = proj.children[0].children[0]
  match source_map.get_token_span(item.id(), "text") {
    Some(span) =>
      inspect(source[span.start:span.end].to_owned(), content="first")
    None => fail("expected ordered list item text span")
  }
}

///|
test "view: ordered list keeps ordered kind tag from payload" {
  let source = "1. first\n2. second\n"
  let (proj, _) = parse_to_proj_node(markdown_projection_test_source, source)
  let source_map = @core.SourceMap::from_ast(proj)
  let view = proj_to_view_node(proj, source_map, source_text=Some(source))
  inspect(view.children[0].kind_tag, content="OrderedList")
}

///|
test "source map: outer ordered item marker wins over nested bullet" {
  let source = "1. parent\n   - child\n"
  let (proj, _) = parse_to_proj_node(markdown_projection_test_source, source)
  let source_map = @core.SourceMap::from_ast(proj)
  let (cst, _) = @md_cst.parse(markdown_projection_test_source, source)
  populate_token_spans(source_map, @seam.SyntaxNode(cst), proj)
  let item = proj.children[0].children[0]
  match source_map.get_token_span(item.id(), "text") {
    Some(span) =>
      inspect(source[span.start:span.start + 6].to_owned(), content="parent")
    None => fail("expected outer ordered list item text span")
  }
}

///|
test "projection: code block" {
  let (proj, _) = parse_to_proj_node(
    markdown_projection_test_source, "```js\nconsole.log(42)\n```",
  )
  inspect(proj.children.length(), content="1")
}

///|
test "projection: html block" {
  let source = "# Before\n\n<div>\nraw\n</div>\n\nAfter"
  let (proj, _) = parse_to_proj_node(markdown_projection_test_source, source)
  inspect(proj.children.length(), content="3")
  match proj.children[1].kind.view() {
    @markdown.View::HtmlBlock(value~) =>
      inspect(value, content="<div>\nraw\n</div>\n")
    _ => fail("expected html block payload")
  }
  let source_map = @core.SourceMap::from_ast(proj)
  let (cst, _) = @md_cst.parse(markdown_projection_test_source, source)
  populate_token_spans(source_map, @seam.SyntaxNode(cst), proj)
  // Verify the "text" span covers the raw HTML content
  match source_map.get_token_span(proj.children[1].id(), "text") {
    Some(range) =>
      inspect(source[range.start:range.end], content="<div>\nraw\n</div>\n")
    None => fail("expected text span for html block")
  }
}

///|
test "projection: mixed blocks" {
  let source = "# Title\n\nSome text.\n\n- item one\n- item two\n\nMore text."
  let (proj, _) = parse_to_proj_node(markdown_projection_test_source, source)
  inspect(proj.children.length(), content="4")
}

///|
test "projection: node positions span source text" {
  let source = "# Hello\n\nWorld"
  let (proj, _) = parse_to_proj_node(markdown_projection_test_source, source)
  inspect(proj.start, content="0")
  inspect(proj.children[0].start, content="0")
}

///|
test "projection: IDs are unique" {
  let (proj, _) = parse_to_proj_node(
    markdown_projection_test_source, "# H1\n\n- a\n- b",
  )
  let ids : Array[Int32] = []
  fn collect(node : @core.ProjNode[@markdown.Node]) {
    ids.push(node.node_id)
    for child in node.children {
      collect(child)
    }
  }
  collect(proj)
  let unique : Map[Int32, Bool] = Map([])
  let mut all_unique = true
  for id in ids {
    if unique.get(id) == Some(true) {
      all_unique = false
    }
    unique[id] = true
  }
  inspect(all_unique, content="true")
}

///|
test "projection: incremental reparse preserves IDs" {
  let source = "# Hello\n\nWorld"
  let edited_source = "# Hello\n\nWorld!"
  let parser = @loom.Parser(
    source,
    @md_cst.language,
    source_id=markdown_projection_test_source,
  )
  let counter : Ref[Int32] = Ref(0)
  // First projection
  let snap1 = parser.snapshot()
  let proj1 = syntax_to_proj_node(
    markdown_projection_test_source,
    snap1.syntax,
    counter,
    diagnostics=snap1.diagnostics,
  )
  let heading_id = proj1.children[0].node_id
  let para_id = proj1.children[1].node_id
  // Incremental edit: change "World" to "World!"
  let edit = @text_change.ChangeSet::replace(
    old_length=source.length(),
    start=9,
    end=14,
    text="World!",
  )
  let snap2 = parser.apply_changes(edit)
  assert_eq(snap2.source, edited_source)
  // Second projection with reconciliation
  let proj2_raw = syntax_to_proj_node(
    markdown_projection_test_source,
    snap2.syntax,
    counter,
    diagnostics=snap2.diagnostics,
  )
  let proj2 = @core.reconcile(markdown_ops, proj1, proj2_raw, counter)
  // IDs should be preserved for unchanged structure
  inspect(proj2.children[0].node_id == heading_id, content="true")
  // Paragraph content changed, but structure is same — ID preserved
  inspect(proj2.children[1].node_id == para_id, content="true")
}

///|
test "projection: incremental quote edit matches fresh shape ranges and identity" {
  let source = "> quote\n\n# Heading\n"
  let edited_source = "> quoted\n\n# Heading\n"
  let parser = @loom.Parser(
    source,
    @md_cst.language,
    source_id=markdown_projection_test_source,
  )
  let counter : Ref[Int32] = Ref(0)
  let snap1 = parser.snapshot()
  let initial = syntax_to_proj_node(
    markdown_projection_test_source,
    snap1.syntax,
    counter,
    diagnostics=snap1.diagnostics,
  )
  let quote_id = initial.children[0].node_id
  let heading_id = initial.children[1].node_id
  let edit = @text_change.ChangeSet::replace(
    old_length=source.length(),
    start=2,
    end=7,
    text="quoted",
  )
  let snap2 = parser.apply_changes(edit)
  assert_eq(snap2.source, edited_source)
  let raw = syntax_to_proj_node(
    markdown_projection_test_source,
    snap2.syntax,
    counter,
    diagnostics=snap2.diagnostics,
  )
  let incremental = @core.reconcile(markdown_ops, initial, raw, counter)
  let (fresh, _) = parse_to_proj_node(
    markdown_projection_test_source, edited_source,
  )
  let incremental_map = source_map_for(edited_source, incremental)
  let fresh_map = source_map_for(edited_source, fresh)
  assert_eq(incremental, fresh)
  assert_eq(incremental_map, fresh_map)
  assert_eq(incremental.children[0].node_id, quote_id)
  assert_eq(incremental.children[1].node_id, heading_id)
  assert_heading_text(incremental.children[1].kind, 1, "Heading")
}

///|
test "projection: incremental quote insertion keeps following heading identity" {
  let source = "# Heading\n"
  let edited_source = "> quote\n\n# Heading\n"
  let parser = @loom.Parser(
    source,
    @md_cst.language,
    source_id=markdown_projection_test_source,
  )
  let counter : Ref[Int32] = Ref(0)
  let snap1 = parser.snapshot()
  let initial = syntax_to_proj_node(
    markdown_projection_test_source,
    snap1.syntax,
    counter,
    diagnostics=snap1.diagnostics,
  )
  let heading_id = initial.children[0].node_id
  let edit = @text_change.ChangeSet::insert(
    old_length=source.length(),
    at=0,
    text="> quote\n\n",
  )
  let snap2 = parser.apply_changes(edit)
  assert_eq(snap2.source, edited_source)
  let raw = syntax_to_proj_node(
    markdown_projection_test_source,
    snap2.syntax,
    counter,
    diagnostics=snap2.diagnostics,
  )
  let incremental = @core.reconcile(markdown_ops, initial, raw, counter)
  let (fresh, _) = parse_to_proj_node(
    markdown_projection_test_source, edited_source,
  )
  assert_eq(incremental.children.length(), fresh.children.length())
  assert_eq(incremental.children[1].kind, fresh.children[1].kind)
  assert_eq(incremental.children[1].start, fresh.children[1].start)
  assert_eq(incremental.children[1].end, fresh.children[1].end)
  assert_eq(incremental.children[1].node_id, heading_id)
}

///|
test "projection: reference definition insertion preserves following blocks" {
  let prefix = "[ref]: /target\n\n"
  let source = "# Heading\n\nBody [link][ref].\n"
  let edited_source = prefix + source
  let parser = @loom.Parser(
    source,
    @md_cst.language,
    source_id=markdown_projection_test_source,
  )
  // Keep one allocator across both projections and reconciliation so IDs stay deterministic.
  let counter : Ref[Int32] = Ref(0)
  let snap1 = parser.snapshot()
  let initial = syntax_to_proj_node(
    markdown_projection_test_source,
    snap1.syntax,
    counter,
    diagnostics=snap1.diagnostics,
  )
  assert_eq(initial.children.length(), 2)
  let heading_id = initial.children[0].node_id
  let paragraph_id = initial.children[1].node_id
  let edit = @text_change.ChangeSet::insert(
    old_length=source.length(),
    at=0,
    text=prefix,
  )
  let snap2 = parser.apply_changes(edit)
  assert_eq(snap2.source, edited_source)
  let raw = syntax_to_proj_node(
    markdown_projection_test_source,
    snap2.syntax,
    counter,
    diagnostics=snap2.diagnostics,
  )
  let incremental = @core.reconcile(markdown_ops, initial, raw, counter)
  let (fresh, errors) = parse_to_proj_node(
    markdown_projection_test_source, edited_source,
  )
  assert_eq(errors.length(), 0)
  assert_eq(incremental.children.length(), 2)
  assert_eq(incremental, fresh)
  assert_eq(
    source_map_for(edited_source, incremental),
    source_map_for(edited_source, fresh),
  )
  assert_eq(incremental.children[0].start, prefix.length())
  assert_eq(incremental.children[0].node_id, heading_id)
  assert_eq(incremental.children[1].node_id, paragraph_id)
  match incremental.children {
    [heading, paragraph] => {
      assert_heading_text(heading.kind, 1, "Heading")
      assert_true(paragraph.kind.view() is @markdown.View::Paragraph)
    }
    _ => fail("expected reference definition to stay outside projection")
  }
}

///|
test "markdown_ops parity and offset-independent semantic equality" {
  let source = "# Title\n\n- item\n\n1. first\n2. second\n\n```js\ncode\n```\n"
  let (proj, errors) = parse_to_proj_node(
    markdown_projection_test_source, source,
  )
  assert_eq(errors.length(), 0)
  inspect((markdown_ops.kind_tag)(proj.kind), content="Document")
  inspect((markdown_ops.label)(proj.kind), content="[4 blocks]")
  inspect((markdown_ops.placeholder)(proj.kind), content="...")
  inspect((markdown_ops.kind_tag)(proj.children[0].kind), content="H1")
  inspect((markdown_ops.label)(proj.children[0].kind), content="Title")
  inspect((markdown_ops.kind_tag)(proj.children[1].kind), content="List")
  inspect((markdown_ops.label)(proj.children[1].kind), content="[1 items]")
  inspect(
    (markdown_ops.kind_tag)(proj.children[1].children[0].kind),
    content="UnorderedListItem",
  )
  inspect(
    (markdown_ops.label)(proj.children[1].children[0].kind),
    content="item",
  )
  inspect((markdown_ops.kind_tag)(proj.children[2].kind), content="OrderedList")
  inspect((markdown_ops.kind_tag)(proj.children[3].kind), content="Code(js)")
  inspect((markdown_ops.unparse)(proj.children[0].kind), content="# Title")
  // Semantic equality ignores absolute Source Origins across leading shifts.
  let (shifted, _) = parse_to_proj_node(
    markdown_projection_test_source,
    "\n\n" + source,
  )
  assert_true(proj.children[0].kind != shifted.children[0].kind)
  assert_true(node_semantic_eq(proj.children[0].kind, shifted.children[0].kind))
  // Move payload equality ignores ordered-list item markers across renumbering.
  let item_a = proj.children[2].children[0].kind
  let (renumbered, _) = parse_to_proj_node(
    markdown_projection_test_source, "2. first\n1. second\n",
  )
  let item_a_renumbered = renumbered.children[0].children[0].kind
  assert_true(node_move_payload_eq(item_a, item_a_renumbered))
}

///|
test "markdown_ops preserves CodeBlockKind distinctions across unparse, same_kind, and semantic_eq" {
  let (indented_doc, _) = parse_to_proj_node(
    markdown_projection_test_source, "    alpha\n\n    beta\n",
  )
  let (closed_doc, _) = parse_to_proj_node(
    markdown_projection_test_source, "```\nalpha\n\nbeta\n```\n",
  )
  let (unclosed_doc, _) = parse_to_proj_node(
    markdown_projection_test_source, "```\nalpha\n\nbeta\n",
  )
  let indented = indented_doc.children[0].kind
  let closed = closed_doc.children[0].kind
  let unclosed = unclosed_doc.children[0].kind

  inspect((markdown_ops.unparse)(indented), content="    alpha\n\n    beta")
  inspect((markdown_ops.unparse)(closed), content="```\nalpha\n\nbeta\n```")
  inspect((markdown_ops.unparse)(unclosed), content="```\nalpha\n\nbeta")
  inspect((markdown_ops.kind_tag)(indented), content="Code")
  assert_false((markdown_ops.same_kind)(indented, closed))
  assert_true((markdown_ops.same_kind)(closed, unclosed))
  assert_false(node_semantic_eq(indented, closed))
  assert_false(node_semantic_eq(closed, unclosed))
  for block in [indented, closed, unclosed] {
    let (reparsed, _) = parse_to_proj_node(
      markdown_projection_test_source,
      (markdown_ops.unparse)(block),
    )
    assert_true(node_semantic_eq(block, reparsed.children[0].kind))
  }
}
