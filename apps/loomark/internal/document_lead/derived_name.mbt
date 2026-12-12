///|
let name_source_id : @loom.SourceId = @loom.SourceId(
  "loomark-source-repository-name",
)

///|
fn first_readable_line(text : String) -> String? {
  text
  .replace_all(old="\r\n", new="\n")
  .replace_all(old="\r", new="\n")
  .split("\n")
  .map(line => line.trim())
  .find_first(line => !line.is_empty())
  .map(line => line.to_owned())
}

///|
fn readable_name(node : @markdown.MarkdownIR, source : String) -> String {
  readable_text(node, Some(source))
  .map(text => first_readable_line(text).unwrap_or(""))
  .unwrap_or("")
}

///|
pub fn derive_name(source : String) -> String {
  let (cst, diagnostics) = @markdown.parse_cst(name_source_id, source) catch {
    _ => return ""
  }
  let root = @seam.SyntaxNode::from_cst(cst)
  let document = @markdown.experimental_markdown_ir_from_syntax_with_diagnostics(
    name_source_id,
    root,
    diagnostics,
    extensions=@markdown.MarkdownExtensions::task_list(),
  )
  guard document.view() is @markdown.Document else { return "" }
  for child in document.children() {
    let name = readable_name(child, source)
    if !name.is_empty() {
      return name
    }
  }
  ""
}
