///|
test "heading then paragraph → SectionIntro" {
  let doc = @md.parse("# Title\n\nIntroduction\n").root()
  let map = @semantic.annotate_symbolic(doc)
  inspect(map[1], content="RuleBased(SectionIntro)")
  inspect(map[0], content="Unknown")
}

///|
test "first paragraph → Abstract" {
  let doc = @md.parse("Opening paragraph\n\nSecond paragraph\n").root()
  let map = @semantic.annotate_symbolic(doc)
  inspect(map[0], content="RuleBased(Abstract)")
  inspect(map[1], content="Unknown")
}

///|
test "paragraph before code block → CodeExplanation" {
  let doc = @md.parse(
    "## Example\n\nSection intro\n\nHere is the code:\n\n```moonbit\nlet x = 1\n```\n",
  ).root()
  let map = @semantic.annotate_symbolic(doc)
  inspect(map[1], content="RuleBased(SectionIntro)")
  inspect(map[2], content="RuleBased(CodeExplanation)")
}

///|
test "list after heading → KeyPoints" {
  let doc = @md.parse("# Features\n\n- Fast\n- Safe\n").root()
  let map = @semantic.annotate_symbolic(doc)
  inspect(map[1], content="RuleBased(KeyPoints)")
}

///|
test "ordered list after heading → KeyPoints" {
  let doc = @md.parse("# Steps\n\n1. First\n2. Second\n").root()
  let map = @semantic.annotate_symbolic(doc)
  inspect(map[1], content="RuleBased(KeyPoints)")
}

///|
test "SectionIntro takes priority over CodeExplanation" {
  let doc = @md.parse(
    "# Demo\n\nAfter heading and before code\n\n```\nx = 1\n```\n",
  ).root()
  let map = @semantic.annotate_symbolic(doc)
  inspect(map[1], content="RuleBased(SectionIntro)")
}

///|
test "non-Document input → empty array" {
  let block = @md.parse("just a paragraph\n").root().children()[0]
  assert_true(block.view() is @md.View::Paragraph)
  let map = @semantic.annotate_symbolic(block)
  inspect(map.length(), content="0")
}

///|
test "empty document → empty array" {
  let doc = @md.parse("").root()
  let map = @semantic.annotate_symbolic(doc)
  inspect(map.length(), content="0")
}

///|
test "mixed document — full annotation" {
  let doc = @md.parse(
    "Abstract paragraph\n\n# Overview\n\nSection intro\n\n## Features\n\n- A\n- B\n\nCode explanation\n\n```moonbit\nfn main {}\n```\n",
  ).root()
  let map = @semantic.annotate_symbolic(doc)
  inspect(map[0], content="RuleBased(Abstract)")
  inspect(map[1], content="Unknown")
  inspect(map[2], content="RuleBased(SectionIntro)")
  inspect(map[3], content="Unknown")
  inspect(map[4], content="RuleBased(KeyPoints)")
  inspect(map[5], content="RuleBased(CodeExplanation)")
  inspect(map[6], content="Unknown")
}
