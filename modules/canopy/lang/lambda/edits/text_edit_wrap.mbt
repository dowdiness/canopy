///|
fn compute_wrap_lambda(
  ctx : EditContext[@ast.Term],
  node_id : NodeId,
  var_name : String,
) -> EditResult raise EditError {
  let (node, range) = ctx.resolve(node_id)
  ensure_replaceable_node_range(ctx, node_id)
  let wrapped = @ast.print_term(@ast.Term::Lam(var_name, node.kind))
  let wrapped = match find_parent(ctx.registry, node_id) {
    Some(_) => "(" + wrapped + ")"
    None => wrapped
  }
  Some(
    (
      [
        {
          start: range.start,
          delete_len: range.end - range.start,
          inserted: wrapped,
        },
      ],
      RestoreCursor,
    ),
  )
}

///|
fn compute_wrap_app(
  ctx : EditContext[@ast.Term],
  node_id : NodeId,
) -> EditResult raise EditError {
  let (node, range) = ctx.resolve(node_id)
  ensure_replaceable_node_range(ctx, node_id)
  let wrapped = @ast.print_term(App(node.kind, Var("a")))
  Some(
    (
      [
        {
          start: range.start,
          delete_len: range.end - range.start,
          inserted: wrapped,
        },
      ],
      RestoreCursor,
    ),
  )
}

///|
fn compute_wrap_if(
  ctx : EditContext[@ast.Term],
  node_id : NodeId,
) -> EditResult raise EditError {
  let (node, range) = ctx.resolve(node_id)
  ensure_replaceable_node_range(ctx, node_id)
  let wrapped = @ast.print_term(If(Int(0), node.kind, Int(0)))
  // "if 0 then ..." — condition placeholder "0" starts at offset 3
  let condition_pos = range.start + 3
  Some(
    (
      [
        {
          start: range.start,
          delete_len: range.end - range.start,
          inserted: wrapped,
        },
      ],
      MoveCursor(position=condition_pos),
    ),
  )
}

///|
fn compute_wrap_bop(
  ctx : EditContext[@ast.Term],
  node_id : NodeId,
  op : @ast.Bop,
) -> EditResult raise EditError {
  let (node, range) = ctx.resolve(node_id)
  ensure_replaceable_node_range(ctx, node_id)
  let wrapped = @ast.print_term(Bop(op, node.kind, Int(0)))
  // "expr + 0" — the printer emits no redundant outer parens (loom printer
  // catamorphism migration), so the placeholder "0" is the final character.
  let placeholder_pos = range.start + wrapped.length() - 1
  Some(
    (
      [
        {
          start: range.start,
          delete_len: range.end - range.start,
          inserted: wrapped,
        },
      ],
      MoveCursor(position=placeholder_pos),
    ),
  )
}

///|
fn compute_insert_child(
  ctx : EditContext[@ast.Term],
  parent : NodeId,
  index : Int32,
  kind : @ast.Term,
) -> EditResult raise EditError {
  if index < 0 {
    raise Invariant(detail="Negative index")
  }
  let { source_text, source_map, registry, .. } = ctx
  let placeholder = placeholder_text_for_kind(kind)
  guard registry.get(parent) is Some(parent_node) else {
    raise NodeNotFound(action="Wrap", node_id=parent)
  }
  guard source_map.get(parent) is Some(parent_range) else {
    raise NodeNotInSourceMap(action="Wrap parent", node_id=parent)
  }
  match parent_node.kind {
    @ast.Term::Module(_, _) => {
      let definition = "let x = " + placeholder
      let children = parent_node.children
      let body_index = children.length() - 1
      let edit : SpanEdit = if index >= body_index &&
        body_index > 0 &&
        source_map.get(children[body_index].id()) is Some(body_range) &&
        body_range.start == body_range.end {
        // The body has no source text, so append after the last definition.
        let previous = children[body_index - 1].id()
        guard source_map.get(previous) is Some(range) else {
          raise NodeNotInSourceMap(action="Insert after", node_id=previous)
        }
        { start: range.end, delete_len: 0, inserted: "\n" + definition, }
      } else {
        let next = children[@cmp.minimum(index, body_index)].id()
        guard source_map.get(next) is Some(range) else {
          raise NodeNotInSourceMap(action="Insert before", node_id=next)
        }
        // An empty block's omitted body sits at the end of the block, after
        // the closing brace if there is one.
        let start = if children is [{ kind: Unit, .. }] &&
          source_text[:range.start] is [.., '}'] {
          range.start - 1
        } else {
          range.start
        }
        { start, delete_len: 0, inserted: definition + "\n", }
      }
      Some(([edit], RestoreCursor))
    }
    _ => {
      ensure_replaceable_node_range(ctx, parent)
      // Re-render whole parent with new child inserted
      let new_child = ProjNode(kind, 0, 0, 0, [])
      let new_parent = insert_child_at(parent_node, index, new_child)
      let new_text = @ast.print_term(new_parent.kind)
      Some(
        (
          [
            {
              start: parent_range.start,
              delete_len: parent_range.end - parent_range.start,
              inserted: new_text,
            },
          ],
          RestoreCursor,
        ),
      )
    }
  }
}
