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
  for cursor = 0; cursor + needle_len <= haystack.length(); {
    match haystack[cursor:].find(needle) {
      Some(rel) => {
        let pos = cursor + rel
        matches.push(pos)
        continue pos + 1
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
    Preamble =>
      for scope in after_snapshot.scopes {
        if scope.kind is Preamble {
          break Some(scope.id)
        }
      } nobreak {
        None
      }
    Section(depth~) =>
      for scope in after_snapshot.scopes {
        if scope.block_start == target.block_start &&
          scope.kind == Section(depth~) {
          break Some(scope.id)
        }
      } nobreak {
        None
      }
  }
}

///|
pub fn Snapshot::apply_edit(
  self : Snapshot,
  request : EditRequest,
) -> EditOutcome raise EditRefusal {
  if request.expected_hash != self.source_hash {
    raise StaleSource(
      expected_hash=request.expected_hash,
      actual_hash=self.source_hash,
    )
  }
  let (target, edit_start, edit_end, replacement) = match request.op {
    Replace(scope~, content~) => {
      guard self.scope(scope) is Some(target) else {
        raise UnknownScope(scope~)
      }
      (target, target.span_start, target.span_end, content)
    }
    ReplaceExact(scope~, old~, new~) => {
      guard self.scope(scope) is Some(target) else {
        raise UnknownScope(scope~)
      }
      if old.is_empty() {
        raise EmptyMatchPattern(scope~)
      }
      let slice = self.source[target.span_start:target.span_end]
      match find_exact_occurrences(slice, old[:]) {
        [] => raise NoMatch(scope~)
        [rel] => {
          let start = target.span_start + rel
          (target, start, start + old.length(), new)
        }
        matches => {
          let lines = matches.map(rel => {
            self.line_index.line_col(target.span_start + rel).line + 1
          })
          raise MultipleMatches(
            scope~,
            lines=ReadOnlyArray::from_array(lines),
          )
        }
      }
    }
  }
  let change_set = @text_change.ChangeSet::replace(
    old_length=self.source.length(),
    start=edit_start,
    end=edit_end,
    text=replacement,
  ) catch {
    err => abort("internal ChangeSet invariant violated: \{err}")
  }
  let after_source = change_set.apply(self.source[:]) catch {
    err => abort("internal ChangeSet apply invariant violated: \{err}")
  }
  let after_snapshot = Snapshot::parse(after_source)
  verify_outer_structure(
    target,
    self.document.root().children(),
    after_snapshot.document.root().children(),
    after_snapshot.line_index,
  )
  let new_diags = find_new_diagnostics(
    self.diagnostics,
    after_snapshot.diagnostics,
    change_set,
  )
  if !new_diags.is_empty() {
    raise NewDiagnostics(diagnostics=new_diags)
  }
  {
    source: after_source,
    source_hash: after_snapshot.source_hash,
    target_scope: resolve_updated_scope(target, after_snapshot),
    diagnostics: after_snapshot.diagnostics,
  }
}
