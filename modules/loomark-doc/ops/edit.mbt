///|
fn find_exact_occurrences(
  haystack : StringView,
  needle : StringView,
) -> Array[Int32] {
  let matches : Array[Int32] = []
  let needle_len = needle.length()
  if needle_len == 0 {
    return matches
  }
  let mut cursor = 0
  while cursor + needle_len <= haystack.length() {
    match haystack[cursor:].find(needle) {
      Some(rel) => {
        let pos = cursor + rel
        matches.push(pos)
        cursor = pos + 1
      }
      None => break
    }
  }
  matches
}

///|
fn resolve_updated_scope(
  target : Scope,
  after_snapshot : Snapshot,
) -> ScopeId? {
  match target.kind {
    Document => Some(ScopeId("doc"))
    Preamble => {
      for scope in after_snapshot.scopes {
        if scope.kind is Preamble {
          return Some(scope.id)
        }
      }
      None
    }
    Section(depth~) => {
      for scope in after_snapshot.scopes {
        if scope.block_start == target.block_start &&
          scope.kind == Section(depth~) {
          return Some(scope.id)
        }
      }
      None
    }
  }
}

///|
pub fn Snapshot::apply_edit(
  self : Snapshot,
  request : EditRequest,
) -> Result[EditOutcome, EditRefusal] {
  if request.expected_hash != self.source_hash {
    return Err(
      StaleSource(
        expected_hash=request.expected_hash,
        actual_hash=self.source_hash,
      ),
    )
  }
  let (scope_id, edit_start, edit_end, replacement) = match request.op {
    Replace(scope~, content~) =>
      match self.scope(scope) {
        Some(target) => (scope, target.span_start, target.span_end, content)
        None => return Err(UnknownScope(scope~))
      }
    ReplaceExact(scope~, old~, new~) =>
      match self.scope(scope) {
        Some(target) => {
          let slice = self.source[target.span_start:target.span_end]
          let matches = find_exact_occurrences(slice, old[:])
          match matches.length() {
            0 => return Err(NoMatch(scope~))
            1 => {
              let start = target.span_start + matches[0]
              (scope, start, start + old.length(), new)
            }
            _ => {
              let lines = matches.map(rel => {
                self.line_index.line_col(target.span_start + rel).line + 1
              })
              return Err(
                MultipleMatches(scope~, lines=ReadOnlyArray::from_array(lines)),
              )
            }
          }
        }
        None => return Err(UnknownScope(scope~))
      }
  }
  let target = self.scope(scope_id).unwrap()
  let change_set = @text_change.ChangeSet::replace(
    old_length=self.source.length(),
    start=edit_start,
    end=edit_end,
    text=replacement,
  ) catch {
    err => return Err(InvalidEncoding(reason="\{err}"))
  }
  let after_source = change_set.apply(self.source[:]) catch {
    err => return Err(InvalidEncoding(reason="\{err}"))
  }
  let parser = @markdown.IncrementalParser::IncrementalParser(
    self.source,
    source_id=ops_source_id,
    extensions=@markdown.Extensions::task_list(),
  )
  let prev = parser.latest_update().as_previous()
  parser.apply_changes(change_set) catch {
    _ => return Err(InvalidEncoding(reason="incremental parser source mismatch"))
  }
  let after_update = parser.latest_update()
  let after_snapshot = Snapshot::from_update(after_source, after_update)
  let before_blocks = self.update.top_level_blocks()
  let after_blocks = after_update.top_level_blocks(previous=prev)
  if verify_outer_structure(
      target,
      before_blocks,
      after_blocks,
      after_snapshot.line_index,
    )
    is Some(refusal) {
    return Err(refusal)
  }
  let new_diags = find_new_diagnostics(
    self.diagnostics,
    after_snapshot.diagnostics,
    change_set,
  )
  if !new_diags.is_empty() {
    return Err(NewDiagnostics(diagnostics=new_diags))
  }
  Ok({
    source: after_source,
    source_hash: after_snapshot.source_hash,
    target_scope: resolve_updated_scope(target, after_snapshot),
    diagnostics: after_snapshot.diagnostics,
  })
}
