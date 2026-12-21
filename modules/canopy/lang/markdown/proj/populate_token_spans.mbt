///| Extract token spans from the Markdown CST into the SourceMap.

///|
pub fn populate_token_spans(
  source_map : @core.SourceMap,
  syntax_root : @seam.SyntaxNode,
  proj_root : @core.ProjNode[@markdown.Node],
) -> Unit {
  populate_block(source_map, syntax_root, proj_root)
}

///|
/// Set a token span from a single specific token.
fn set_token_span(
  source_map : @core.SourceMap,
  syntax_node : @seam.SyntaxNode,
  proj_id : @core.NodeId,
  role : String,
  kind : @md_syntax.SyntaxKind,
) -> Unit {
  source_map.set_span_from_token(proj_id, role, syntax_node, kind.to_raw())
}

///|
fn find_token_direct_or_descendant(
  syntax_node : @seam.SyntaxNode,
  kind : @md_syntax.SyntaxKind,
) -> @seam.SyntaxToken? {
  match syntax_node.token(kind.to_raw()) {
    Some(tok) => Some(tok)
    None =>
      syntax_node.all_tokens().find_first(tok => tok.kind() == kind.to_raw())
  }
}

///|
fn content_end_before_suffix(
  syntax_node : @seam.SyntaxNode,
  suffix_start : Int32,
) -> Int32 {
  let newline_raw = @md_syntax.SyntaxKind::NewlineToken.to_raw()
  let mut content_end = suffix_start
  for newline in syntax_node.all_tokens() {
    if newline.kind() == newline_raw && newline.end() <= suffix_start {
      content_end = newline.start()
    }
  }
  content_end
}

///|
/// Set a "text" span covering all inline content after a structural prefix.
/// For ATX headings, content starts after AtxHeadingMarkerToken. For setext
/// headings, content ends before SetextHeadingUnderlineToken.
/// For paragraphs/list items: content starts after ListMarkerToken (if any),
/// ends at node end. This captures all inline tokens (text, bold, italic, etc.)
/// as a single contiguous span.
fn set_content_span(
  source_map : @core.SourceMap,
  syntax_node : @seam.SyntaxNode,
  proj_id : @core.NodeId,
  role : String,
  prefix_kind : @md_syntax.SyntaxKind?,
  suffix_kind~ : @md_syntax.SyntaxKind? = None,
) -> Unit {
  let content_start = match prefix_kind {
    Some(kind) =>
      match find_token_direct_or_descendant(syntax_node, kind) {
        Some(tok) => tok.end()
        None => syntax_node.start()
      }
    None => syntax_node.start()
  }
  let mut content_end = match suffix_kind {
    Some(kind) =>
      // End before the suffix token (e.g., closing fence)
      match find_token_direct_or_descendant(syntax_node, kind) {
        Some(tok) => content_end_before_suffix(syntax_node, tok.start())
        None => syntax_node.end()
      }
    None => syntax_node.end()
  }
  // Trim trailing newline if it's at the end
  let newline_raw = @md_syntax.SyntaxKind::NewlineToken.to_raw()
  for tok in syntax_node.all_tokens() {
    if tok.kind() == newline_raw && tok.end() == content_end {
      content_end = tok.start()
      break
    }
  }
  if content_start < content_end {
    source_map.set_token_span(
      proj_id,
      role,
      @core.Range::new(content_start, content_end),
    )
  }
}

///|
fn populate_block(
  source_map : @core.SourceMap,
  syntax_node : @seam.SyntaxNode,
  proj_node : @core.ProjNode[@markdown.Node],
) -> Unit {
  let id = proj_node.id()
  match proj_node.kind.view() {
    @markdown.View::BlockQuote
    | @markdown.View::ThematicBreak
    | @markdown.View::Recovered(..)
    | @markdown.View::Unsupported(..)
    | @markdown.View::Raw(..) => return
    @markdown.View::Document => {
      let syntax_children = collect_block_children(syntax_node)
      guard proj_node.children.length() == syntax_children.length() else {
        abort(
          "Markdown token-span child mismatch for Document: syntax=" +
          syntax_children.length().to_string() +
          " proj=" +
          proj_node.children.length().to_string(),
        )
      }
      for i in 0..<syntax_children.length() {
        populate_block(source_map, syntax_children[i], proj_node.children[i])
      }
    }
    @markdown.View::Heading(..) =>
      match
        syntax_node.token(@md_syntax.SyntaxKind::AtxHeadingMarkerToken.to_raw()) {
        Some(_) => {
          set_token_span(
            source_map,
            syntax_node,
            id,
            "marker",
            @md_syntax.SyntaxKind::AtxHeadingMarkerToken,
          )
          set_content_span(
            source_map,
            syntax_node,
            id,
            "text",
            Some(@md_syntax.SyntaxKind::AtxHeadingMarkerToken),
          )
        }
        None =>
          match
            syntax_node.token(
              @md_syntax.SyntaxKind::SetextHeadingUnderlineToken.to_raw(),
            ) {
            Some(_) => {
              set_token_span(
                source_map,
                syntax_node,
                id,
                "marker",
                @md_syntax.SyntaxKind::SetextHeadingUnderlineToken,
              )
              set_content_span(
                source_map,
                syntax_node,
                id,
                "text",
                None,
                suffix_kind=Some(
                  @md_syntax.SyntaxKind::SetextHeadingUnderlineToken,
                ),
              )
            }
            None => ()
          }
      }
    @markdown.View::Paragraph =>
      // Full inline content (no prefix to skip)
      set_content_span(source_map, syntax_node, id, "text", None)
    @markdown.View::ListItem(..) | @markdown.View::OrderedListItem(..) =>
      // Full inline content after this item's own direct marker.
      match list_item_marker_kind(syntax_node) {
        Some(marker_kind) => {
          set_token_span(source_map, syntax_node, id, "marker", marker_kind)
          set_content_span(
            source_map,
            syntax_node,
            id,
            "text",
            Some(marker_kind),
          )
        }
        None => ()
      }
    @markdown.View::UnorderedList(..) | @markdown.View::OrderedList(..) => {
      let syntax_children = collect_syntax_children(
        syntax_node,
        @md_syntax.SyntaxKind::ListItemNode,
      )
      guard proj_node.children.length() == syntax_children.length() else {
        abort(
          "Markdown token-span child mismatch for list: syntax=" +
          syntax_children.length().to_string() +
          " proj=" +
          proj_node.children.length().to_string(),
        )
      }
      for i in 0..<syntax_children.length() {
        populate_block(source_map, syntax_children[i], proj_node.children[i])
      }
    }
    @markdown.View::CodeBlock(..) => {
      set_token_span(
        source_map,
        syntax_node,
        id,
        "fence_open",
        CodeFenceOpenToken,
      )
      // Code content between fences, excluding the exact line terminators
      // after the opening fence and before the closing fence. Newline tokens
      // carry one- or two-code-unit spans, so CR/LF/CRLF are preserved.
      let fence_open_end = match
        syntax_node.token(@md_syntax.SyntaxKind::CodeFenceOpenToken.to_raw()) {
        Some(tok) => tok.end()
        None => syntax_node.start()
      }
      let fence_close_start = match
        syntax_node.token(@md_syntax.SyntaxKind::CodeFenceCloseToken.to_raw()) {
        Some(tok) => tok.start()
        None => syntax_node.end()
      }
      let newline_raw = @md_syntax.SyntaxKind::NewlineToken.to_raw()
      let mut opening_newline : @seam.SyntaxToken? = None
      for newline in syntax_node.all_tokens() {
        if newline.kind() == newline_raw &&
          opening_newline is None &&
          newline.start() >= fence_open_end {
          opening_newline = Some(newline)
        }
      }
      let code_start = match opening_newline {
        Some(newline) => newline.end()
        None => fence_open_end
      }
      let mut code_end = fence_close_start
      for newline in syntax_node.all_tokens() {
        if newline.kind() == newline_raw &&
          newline.start() >= code_start &&
          newline.end() <= fence_close_start {
          code_end = newline.start()
        }
      }
      if code_start <= code_end {
        source_map.set_token_span(
          id,
          "code",
          @core.Range::new(code_start, code_end),
        )
      }
      set_token_span(
        source_map,
        syntax_node,
        id,
        "fence_close",
        CodeFenceCloseToken,
      )
    }
    @markdown.View::HtmlBlock(..) =>
      // Preserve the raw HTML block span including its terminating newline.
      if syntax_node.start() < syntax_node.end() {
        source_map.set_token_span(
          id,
          "text",
          @core.Range::new(syntax_node.start(), syntax_node.end()),
        )
      }
    _ => ()
  }
}

///|
fn list_item_marker_kind(
  syntax_node : @seam.SyntaxNode,
) -> @md_syntax.SyntaxKind? {
  let unordered = syntax_node.token(
    @md_syntax.SyntaxKind::ListMarkerToken.to_raw(),
  )
  let ordered = syntax_node.token(
    @md_syntax.SyntaxKind::OrderedListMarkerToken.to_raw(),
  )
  match (unordered, ordered) {
    (Some(u), Some(o)) =>
      if u.start() < o.start() {
        Some(ListMarkerToken)
      } else {
        Some(OrderedListMarkerToken)
      }
    (Some(_), None) => Some(ListMarkerToken)
    (None, Some(_)) => Some(OrderedListMarkerToken)
    (None, None) => None
  }
}
