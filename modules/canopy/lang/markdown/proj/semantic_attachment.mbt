///|
/// Live semantic document-update view bound to one reactive Markdown parser.
pub struct SemanticAttachment {
  priv parser : @reactive.Parser
  priv updates : @markdown.DocumentUpdates
}

///|
/// Create a semantic attachment reading parse snapshots from `parser`.
pub fn SemanticAttachment::SemanticAttachment(
  parser : @reactive.Parser,
  extensions~ : @markdown.Extensions = @markdown.Extensions::none(),
) -> SemanticAttachment {
  { parser, updates: @markdown.DocumentUpdates(extensions~), }
}

///|
/// Produce the canonical document update for the attached parser's current snapshot.
pub fn SemanticAttachment::document_update(
  self : SemanticAttachment,
) -> @markdown.DocumentUpdate {
  self.updates.update(self.parser.snapshot())
}
