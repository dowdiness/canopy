///|
test "covered removal cannot reuse an incomplete grid" {
  let b = seed("b", "# Beta")
  let c = seed("c", "# Gamma")
  let old = measured(three_cards(), 50)
  let hidden = old.covered().listing([b, c])
  let back = hidden.returned_from([b, c], key="b")
  assert_eq(shown(back.grid), [("b", b.text), ("c", c.text)])
  let next = old.listing([seed("a", "# New"), b, c]).covered().listing([b, c])
  let again = next.returned_from([b, c], key="b")
  assert_true(again.grid == back.grid)
}

///|
test "reuse agrees with a fresh grid after editing, changing keys, filtering and resizing" {
  let prefix = "# Same\n\n" + "abcdefghij".repeat(40)
  let wide = "```\n" + "x".repeat(57) + "\n```"
  let original = [
    seed("a", prefix + "blue"),
    seed("b", wide),
    seed("c", prefix + "green"),
  ]
  let changes = [
    original,
    original.rev(),
    [original[1], original[0], original[2]],
    [seed("d", prefix + "green"), original[1], original[2]],
    [
      { ..original[0], status: Unsaved, deletion: Pending, href: "#/changed", },
      original[1],
      original[2],
    ],
    [seed("a", prefix + "かな"), original[1], original[2]],
    [seed("a", prefix + "green"), original[1], original[2]],
    [original[0], original[2]],
    [..original, seed("z", "# New")],
  ]
  fn draw(index : DocumentIndex[String]) -> DocumentIndex[String] {
    // Distinguish drawings, widths and font choices without depending on DOM metrics.
    let measured = index.pending.map(m => {
      let height = m.width +
        m.lead.primary().length() +
        (if m.japanese { 103 } else { 0 })
      (m, height)
    })
    step(index, CardsMeasured(measured))
  }
  fn fresh(
    seeds : Array[Seed[String]],
    width : Double,
    query : String,
  ) -> DocumentIndex[String] {
    let empty = DocumentIndex(seeds[:], new_href="#/new")
    draw(step(step(empty, GridMeasured(width)), Searched(query)))
  }
  let widths = [608.0, 919.0, 1232.0]
  for query in ["", "same", "blue", "green", "none"] {
    for width in widths {
      let start = fresh(original, width, query).covered()
      for target in widths {
        let resized = step(start, GridMeasured(target))
        for fonts, state in [resized, step(resized, FontsLoaded)] {
          for change, changed in changes {
            let msg : StringView = "query=\{query}, width=\{width}->\{target}, fonts=\{fonts}, change=\{change}"
            let back = state.returned_from(changed[:], key="a")
            let next = draw(back)
            let expected = fresh(changed, target, query)
            assert_true(next.grid == expected.grid, msg~)
            assert_true(next.cards == expected.cards, msg~)
            assert_true(next.matches == expected.matches, msg~)
            assert_true(next.heights == expected.heights, msg~)
            for index in [back, next] {
              let placed = index.grid.unwrap().visible.cards
              let filtered = placed.length() < index.cards.length()
              let visible = card_slots(index)
                .to_array()
                .filter(s => s.rect is Some(_) && (!filtered || s.hit))
              assert_true(visible.length() == placed.length(), msg~)
              let selected = tab_stop(index)
              assert_true(
                visible.filter(s => Some(s.card.key) == selected).length() ==
                placed.length().min(1),
                msg~,
              )
              for slot in visible {
                assert_true(
                  placed.any(p => {
                    p.card == slot.card && Some(p.rect) == slot.rect
                  }),
                  msg~,
                )
              }
            }
          }
        }
      }
    }
  }
}
