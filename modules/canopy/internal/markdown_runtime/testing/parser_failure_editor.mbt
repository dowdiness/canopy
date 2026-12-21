///|
/// Build a Markdown editor whose parser mirror starts out of step with the
/// text authority: the parser holds one blank while the document is empty.
/// Both project to the empty document, so construction succeeds, and the
/// first committed change cannot apply to the parser source, so the parser
/// fails after the text engine accepts it. Production Markdown construction
/// never imports this test-support package.
pub fn new_parser_failure_editor(
  agent_id : String,
) -> @editor.SyncEditor[@markdown.Node] raise {
  let (editor, _) = @editor.SyncEditor::new_with_builder(
    agent_id,
    (source_id, _source, runtime) => {
      let parser = @reactive.ReactiveParser(
        " ",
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
  )
  editor
}
