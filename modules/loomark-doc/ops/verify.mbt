///|
fn collect_diagnostics(
  document : @markdown.Document,
  line_index : @diagnostic.LineIndex,
) -> ReadOnlyArray[DiagnosticItem] {
  let items : Array[DiagnosticItem] = []
  for diag in document.diagnostics().items() {
    let (span_start, span_end) = match diag.labels.get(0) {
      Some(label) => (label.span.range.start.value, label.span.range.end.value)
      None => (0, 0)
    }
    let pos = line_index.line_col(span_start)
    let code = match diag.code {
      Some(c) => c.0
      None => "parse_error"
    }
    items.push({
      code,
      message: diag.message,
      line: pos.line + 1,
      column: pos.column + 1,
      span_start,
      span_end,
    })
  }
  collect_unclosed_fences(document.root(), line_index, items)
  ReadOnlyArray::from_array(items)
}

///|
fn collect_unclosed_fences(
  node : @markdown.Node,
  line_index : @diagnostic.LineIndex,
  out : Array[DiagnosticItem],
) -> Unit {
  if node.view() is @markdown.View::CodeBlock(kind=Fenced(closed=false, ..), ..) {
    let origin = node.origin()
    let pos = line_index.line_col(origin.start)
    out.push({
      code: "unclosed_code_fence",
      message: "unclosed fenced code block",
      line: pos.line + 1,
      column: pos.column + 1,
      span_start: origin.start,
      span_end: origin.end,
    })
  }
  for child in node.children() {
    collect_unclosed_fences(child, line_index, out)
  }
}

///|
fn line_of(line_index : @diagnostic.LineIndex, node : @markdown.Node) -> Int32 {
  line_index.line_col(node.origin().start).line + 1
}

///|
fn verify_surrounding_blocks(
  target : Scope,
  before_blocks : ReadOnlyArray[@markdown.Node],
  after_blocks : ReadOnlyArray[@markdown.Node],
  after_line_index : @diagnostic.LineIndex,
) -> Int32 raise EditRefusal {
  let p = target.block_start
  let q = target.block_end
  let s = before_blocks.length() - q
  let m = after_blocks.length()
  if m < p + s {
    let line = if p < m {
      line_of(after_line_index, after_blocks[p])
    } else {
      target.lines.start
    }
    raise OuterStructureChanged(
      reason="edit merged or removed blocks outside target scope",
      line~,
    )
  }
  for i in 0..<p {
    if !before_blocks[i].structural_eq(after_blocks[i]) {
      raise OuterStructureChanged(
        reason="block before target scope changed structure",
        line=line_of(after_line_index, after_blocks[i]),
      )
    }
  }
  for k in 0..<s {
    let before_node = before_blocks[q + k]
    let after_node = after_blocks[m - s + k]
    if !before_node.structural_eq(after_node) {
      raise OuterStructureChanged(
        reason="block after target scope changed structure",
        line=line_of(after_line_index, after_node),
      )
    }
  }
  m - s
}

///|
fn verify_outer_structure(
  target : Scope,
  before_blocks : ReadOnlyArray[@markdown.Node],
  after_blocks : ReadOnlyArray[@markdown.Node],
  after_line_index : @diagnostic.LineIndex,
) -> Unit raise EditRefusal {
  match target.kind {
    Document => ()
    Preamble => {
      let edited_end = verify_surrounding_blocks(
        target, before_blocks, after_blocks, after_line_index,
      )
      for i in target.block_start..<edited_end {
        if after_blocks[i].view() is @markdown.View::Heading(..) {
          raise OuterStructureChanged(
            reason="preamble edit introduced a heading",
            line=line_of(after_line_index, after_blocks[i]),
          )
        }
      }
    }
    Section(depth~, ..) => {
      let edited_end = verify_surrounding_blocks(
        target, before_blocks, after_blocks, after_line_index,
      )
      let p = target.block_start
      if edited_end <= p {
        raise OuterStructureChanged(
          reason="section heading was removed",
          line=target.lines.start,
        )
      }
      guard after_blocks[p].view() is @markdown.View::Heading(depth=new_depth) &&
        new_depth == depth else {
        raise OuterStructureChanged(
          reason="section heading was removed or changed depth",
          line=line_of(after_line_index, after_blocks[p]),
        )
      }
      for i in (p + 1)..<edited_end {
        if after_blocks[i].view() is @markdown.View::Heading(depth=inner_d) &&
          inner_d <= depth {
          raise OuterStructureChanged(
            reason="section edit introduced a sibling or higher-level heading",
            line=line_of(after_line_index, after_blocks[i]),
          )
        }
      }
    }
  }
}

///|
#valtype
#derive(Eq, Hash)
priv struct DiagKey {
  code : String
  message : String
  span_start : Int32
  span_end : Int32
}

///|
fn find_new_diagnostics(
  before_diags : ReadOnlyArray[DiagnosticItem],
  after_diags : ReadOnlyArray[DiagnosticItem],
  change_set : @text_change.ChangeSet,
) -> ReadOnlyArray[DiagnosticItem] {
  let surviving : Map[DiagKey, Int32] = Map([])
  for d in before_diags {
    let touches = change_set.overlaps(d.span_start, d.span_end) catch {
      err => abort("internal ChangeSet overlaps invariant violated: \{err}")
    }
    if !touches {
      let (proj_start, proj_end) = change_set.project_range(
        d.span_start,
        d.span_end,
      ) catch {
        err =>
          abort("internal ChangeSet project_range invariant violated: \{err}")
      }
      let key : DiagKey = {
        code: d.code,
        message: d.message,
        span_start: proj_start,
        span_end: proj_end,
      }
      surviving[key] = surviving.get(key).unwrap_or(0) + 1
    }
  }
  let added : Array[DiagnosticItem] = []
  for d in after_diags {
    let key : DiagKey = {
      code: d.code,
      message: d.message,
      span_start: d.span_start,
      span_end: d.span_end,
    }
    match surviving.get(key) {
      Some(count) if count > 0 => surviving[key] = count - 1
      _ => added.push(d)
    }
  }
  ReadOnlyArray::from_array(added)
}
