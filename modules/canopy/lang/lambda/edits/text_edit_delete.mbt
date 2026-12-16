///|
using @core {type EditError}

///|
fn replace_range(range : @loomcore.Range, inserted : String) -> EditResult {
  Some(
    (
      [{ start: range.start, delete_len: range.end - range.start, inserted, }],
      RestoreCursor,
    ),
  )
}

///|
fn compute_delete(
  ctx : EditContext[@ast.Term],
  node_id : NodeId,
) -> EditResult raise EditError {
  let (node, range) = ctx.resolve(node_id)
  let placeholder_term = placeholder_term_for_kind(node.kind)
  match find_parent(ctx.registry, node_id) {
    None => {
      ensure_replaceable_node_range(ctx, node_id)
      replace_range(range, @ast.print_term(placeholder_term))
    }
    Some((_, parent_node, _)) if parent_node.kind is @ast.Term::Error(_) =>
      replace_range(range, "")
    Some((parent_id, parent_node, child_index)) if !ctx.source_map.is_synthetic(
        parent_id,
      ) => {
      guard ctx.source_map.get_range(parent_id) is Some(parent_range) else {
        raise NodeNotInSourceMap(action="Delete", node_id=parent_id)
      }
      let new_children : Array[ProjNode[@ast.Term]] = [
        ..parent_node.children[:child_index],
        ProjNode(placeholder_term, node.start, node.end, node.node_id, []),
        ..parent_node.children[child_index + 1:],
      ]
      let new_text = @ast.print_term(
        rebuild_kind(parent_node.kind, new_children),
      )
      replace_range(parent_range, new_text)
    }
    Some(_) => {
      ensure_replaceable_node_range(ctx, node_id)
      replace_range(range, @ast.print_term(placeholder_term))
    }
  }
}
