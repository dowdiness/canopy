///|
fn trim_trailing_eol(source : String, min_end : Int32, raw_end : Int32) -> Int32 {
  let mut end = raw_end
  while end > min_end {
    let cu = source.code_unit_at(end - 1)
    if cu == '\n'.to_int().to_uint16() || cu == '\r'.to_int().to_uint16() {
      end -= 1
    } else {
      break
    }
  }
  end
}

///|
fn span_to_lines(
  line_index : @diagnostic.LineIndex,
  start : Int32,
  end : Int32,
) -> SourceLineSpan {
  let start_line = line_index.line_col(start).line + 1
  let end_offset = if end > start { end - 1 } else { start }
  let end_line = line_index.line_col(end_offset).line + 1
  { start: start_line, end: end_line }
}

///|
fn heading_title(node : @markdown.Node, source : String) -> String {
  let builder = StringBuilder()
  append_heading_text(node, source, builder)
  builder.to_string().trim().to_owned()
}

///|
fn append_heading_text(
  node : @markdown.Node,
  source : String,
  builder : StringBuilder,
) -> Unit {
  match node.view() {
    @markdown.View::Text(value~)
    | @markdown.View::InlineCode(value~)
    | @markdown.View::Autolink(display=value, ..)
    | @markdown.View::Raw(value~)
    | @markdown.View::Recovered(value~) => builder.write_string(value)
    @markdown.View::SoftBreak | @markdown.View::HardBreak(..) =>
      builder.write_char(' ')
    @markdown.View::Unsupported(..) => {
      let origin = node.origin()
      builder.write_string(source[origin.start:origin.end].to_owned())
    }
    _ =>
      for child in node.children() {
        append_heading_text(child, source, builder)
      }
  }
}

///|
fn compute_scope_id(
  kind : ScopeKind,
  ordinal : Int32,
  slice : StringView,
) -> ScopeId {
  match kind {
    Document => ScopeId("doc")
    Preamble => {
      let payload = "preamble:0:\{ordinal}:\{slice}"
      let hex = @crypto.bytes_to_hex_string(
        @crypto.sha256(@utf8.encode(payload[:])),
      )
      ScopeId(hex[0:12].to_owned())
    }
    Section(depth~) => {
      let payload = "section:\{depth}:\{ordinal}:\{slice}"
      let hex = @crypto.bytes_to_hex_string(
        @crypto.sha256(@utf8.encode(payload[:])),
      )
      ScopeId(hex[0:12].to_owned())
    }
  }
}

///|
fn build_scopes(
  source : String,
  blocks : ArrayView[@markdown.TopLevelBlock],
  line_index : @diagnostic.LineIndex,
) -> ReadOnlyArray[Scope] {
  let scopes : Array[Scope] = []
  let total_blocks = blocks.length()
  let doc_end = source.length()
  scopes.push({
    id: ScopeId("doc"),
    kind: Document,
    title: None,
    lines: span_to_lines(line_index, 0, doc_end),
    span_start: 0,
    span_end: doc_end,
    block_start: 0,
    block_end: total_blocks,
  })
  let mut first_heading : Int32? = None
  for i in 0..<total_blocks {
    if blocks[i].node.view() is @markdown.View::Heading(..) {
      first_heading = Some(i)
      break
    }
  }
  guard first_heading is Some(heading_start) else {
    return ReadOnlyArray::from_array(scopes)
  }
  if heading_start > 0 {
    let raw_end = blocks[heading_start - 1].node.origin().end
    let span_end = trim_trailing_eol(source, 0, raw_end)
    let id = compute_scope_id(Preamble, 0, source[0:span_end])
    scopes.push({
      id,
      kind: Preamble,
      title: None,
      lines: span_to_lines(line_index, 0, span_end),
      span_start: 0,
      span_end,
      block_start: 0,
      block_end: heading_start,
    })
  }
  let mut section_ordinal = 0
  for i in heading_start..<total_blocks {
    match blocks[i].node.view() {
      @markdown.View::Heading(depth~) => {
        let mut block_end = total_blocks
        for j in (i + 1)..<total_blocks {
          match blocks[j].node.view() {
            @markdown.View::Heading(depth=next_depth) if next_depth <= depth => {
              block_end = j
              break
            }
            _ => ()
          }
        }
        let span_start = blocks[i].node.origin().start
        let raw_end = blocks[block_end - 1].node.origin().end
        let span_end = trim_trailing_eol(source, span_start, raw_end)
        let kind = Section(depth~)
        let id = compute_scope_id(
          kind,
          section_ordinal,
          source[span_start:span_end],
        )
        section_ordinal += 1
        scopes.push({
          id,
          kind,
          title: Some(heading_title(blocks[i].node, source)),
          lines: span_to_lines(line_index, span_start, span_end),
          span_start,
          span_end,
          block_start: i,
          block_end,
        })
      }
      _ => ()
    }
  }
  ReadOnlyArray::from_array(scopes)
}
