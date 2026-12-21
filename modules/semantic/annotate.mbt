///|
/// Symbolic annotation: assign structural roles based on block position.
///
/// Sliding window over Document(children). Rules are positional:
///   - Paragraph at index 0 (document opens with a paragraph) → Abstract
///   - Paragraph after Heading → SectionIntro
///   - Paragraph before CodeBlock → CodeExplanation
///   - List after Heading → KeyPoints
///   - Everything else → Unknown (not Unclassified — leave room for LLM)
///
/// Priority when multiple rules apply: SectionIntro > CodeExplanation > Abstract.
pub fn annotate_symbolic(doc : @md.Node) -> FixedArray[Confidence[Role]] {
  guard doc.view() is @md.View::Document else { return [] }
  let children = doc.children()
  let result : FixedArray[Confidence[Role]] = FixedArray::make(
    children.length(),
    Unknown,
  )
  for i in 0..<children.length() {
    if classify(i, children) is Some(r) {
      result[i] = RuleBased(r)
    }
  }
  result
}

///|
fn classify(index : Int32, children : ReadOnlyArray[@md.Node]) -> Role? {
  let prev = if index > 0 { Some(children[index - 1].view()) } else { None }
  let next = if index + 1 < children.length() {
    Some(children[index + 1].view())
  } else {
    None
  }
  match children[index].view() {
    @md.View::Paragraph if prev is Some(@md.View::Heading(..)) =>
      Some(SectionIntro)
    @md.View::Paragraph if next is Some(@md.View::CodeBlock(..)) =>
      Some(CodeExplanation)
    @md.View::Paragraph if index == 0 => Some(Abstract)
    @md.View::UnorderedList(..) | @md.View::OrderedList(..) if prev
      is Some(@md.View::Heading(..)) => Some(KeyPoints)
    _ => None
  }
}
