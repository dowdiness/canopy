///|
/// Build a Markdown editor whose initial empty projection is valid, then fail
/// its first incremental parser publication with a real `@loom.SourceMismatch`
/// after the text engine accepts it. Production Markdown construction never
/// imports this test-support package.
pub fn new_parser_failure_editor(
  agent_id : String,
) -> @editor.SyncEditor[@markdown.Node] raise {
  let (editor, _) = @editor.SyncEditor::new_with_builder(
    agent_id,
    (source_id, source, runtime) => {
      let parser = @reactive.ReactiveParser(
        source,
        @md_cst.language,
        source_id~,
        runtime?,
      )
      let ast = @md_proj.derive_markdown_ir(parser)
      (parser, ast)
    },
    (parser, ast, identity_hints) => {
      let memos = @md_proj.build_markdown_projection_memos(
        parser,
        ast,
        identity_hints~,
      )
      (
        memos.0,
        memos.1,
        memos.2,
        @editor.LanguageCapabilities(@md_proj.markdown_ops, to_view_node=(
          proj,
          source_map,
          annotations,
          source_text,
        ) => {
          @md_proj.proj_to_view_node(
            proj,
            source_map,
            annotations~,
            source_text~,
          )
        }),
        (),
      )
    },
    publish_changes=(parser, _changes) => {
      let mismatch = @text_change.ChangeSet::replace(
        old_length=999999,
        start=0,
        end=1,
        text="x",
      ) catch {
        _ => abort("unreachable")
      }
      parser.apply_changes(mismatch)
    },
  )
  editor
}
