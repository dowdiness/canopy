///|
/// Construct a CRDT with the benchmark source already present so the measured
/// operation is only the tail range mutation.
fn apply_phase_text_state(source : String) -> @text.TextState {
  let doc = try! @text.TextState::new("markdown-apply-phase")
  try! doc.insert(@text.Pos::at(0), source)
  doc
}

///|
/// Construct an incremental Markdown parser with the source already parsed.
fn apply_phase_parser(source : String) -> @md_markdown.IncrementalParser {
  @md_markdown.IncrementalParser(source)
}

///|
fn apply_phase_parser_edit(
  parser : @md_markdown.IncrementalParser,
  changes : @text_change.ChangeSet,
) -> Unit {
  parser.apply_changes(changes) catch {
    error => abort("parser benchmark edit failed: " + @debug.to_string(error))
  }
}

///|
/// This alternates an append and its inverse so one mutable document can be
/// reused by the benchmark harness. Divide the reported time by two when
/// comparing one CRDT mutation with one parser mutation below.
test "perf: CRDT tail range mutation pair (250 blocks)" (b : @bench.T) {
  let source = commit_phase_source(250)
  let doc = apply_phase_text_state(source)
  let mut tick = 0
  b.bench(() => {
    if tick % 2 == 0 {
      let end = try! doc.len()
      try! doc.replace_range(@text.Range::from_ints(end, end), "x")
    } else {
      let end = try! doc.len()
      try! doc.replace_range(@text.Range::from_ints(end - 1, end), "")
    }
    tick += 1
    b.keep(try! doc.len())
  })
}

///|
test "perf: parser incremental edit pair without projection (250 blocks)" (
  b : @bench.T,
) {
  let source = commit_phase_source(250)
  let parser = apply_phase_parser(source)
  let appended_source = source + "x"
  let append = @text_change.ChangeSet::insert(
    old_length=source.length(),
    at=source.length(),
    text="x",
  )
  let delete = @text_change.ChangeSet::delete(
    old_length=appended_source.length(),
    start=source.length(),
    end=appended_source.length(),
  )
  let mut tick = 0
  b.bench(() => {
    if tick % 2 == 0 {
      apply_phase_parser_edit(parser, append)
    } else {
      apply_phase_parser_edit(parser, delete)
    }
    tick += 1
    b.keep(tick)
  })
}

///|
test "perf: parser incremental edit pair with AST read (250 blocks)" (
  b : @bench.T,
) {
  let source = commit_phase_source(250)
  let parser = apply_phase_parser(source)
  let appended_source = source + "x"
  let append = @text_change.ChangeSet::insert(
    old_length=source.length(),
    at=source.length(),
    text="x",
  )
  let delete = @text_change.ChangeSet::delete(
    old_length=appended_source.length(),
    start=source.length(),
    end=appended_source.length(),
  )
  let mut tick = 0
  b.bench(() => {
    if tick % 2 == 0 {
      apply_phase_parser_edit(parser, append)
    } else {
      apply_phase_parser_edit(parser, delete)
    }
    let ast = parser.snapshot().root()
    tick += 1
    b.keep(ast)
  })
}
