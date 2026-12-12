///|
test "derive_name uses the first parser-recognized readable line" {
  for
    fixture in [
      ("Ordinary text\ncontinued\n", "Ordinary text"),
      ("## First\n\n> Quoted\n", "First"),
      ("- item\n  # Listed\n", "item"),
      (
        "# **Bold** *italic* `code` [link](https://example.com)\n", "Bold italic code link",
      ),
      ("Setext\n======\n", "Setext"),
      ("> Quoted\n", "Quoted"),
      ("- [ ] Task\n", "Task"),
      ("```md\n# Fenced\n```\n", "# Fenced"),
      ("![Alt text](image.png)\n", "Alt text"),
      ("---\n\nAfter rule\n", "After rule"),
      ("<div>raw</div>\n\nAfter HTML\n", "After HTML"),
      ("# 😀\nBody\n", "😀"),
      ("# Notes 🎉", "Notes 🎉"),
      ("", ""),
      ("  \n\t\n", ""),
      ("# )bad\n", ")bad"),
      ("#   \n", ""),
    ] {
    let (source, expected) = fixture
    assert_eq(derive_name(source), expected)
  }
}

///|
test "malformed and recovered sources remain total" {
  assert_eq(derive_name("# [unterminated\n"), "[unterminated")
}

///|
test "references and continued paragraphs" {
  assert_eq(derive_name("# [Name]\n"), "[Name]")
  assert_eq(derive_name("# [Name]\n\n[Name]: /destination\n"), "Name")
  assert_eq(derive_name("*Name\ncontinued*\n"), "Name")
}

///|
test "bench: derive name for large document" (b : @bench.T) {
  let source = "# Stable\n" + String::make(256 * 1024, 'x')
  b.bench(fn() { b.keep(derive_name(source)) })
}
