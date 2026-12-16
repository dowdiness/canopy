///|
/// Two cards side by side, a wide card under both, and a short card that
/// sits beside the wide one in the third column.
///
/// a a b b c
/// w w w w c
///         d
let wide_card_under_two : Array[Placed[String]] = [
  {
    card: Card::of(seed("a", "a"), None),
    rect: { left: 0, top: 0, width: 100, height: 50, },
  },
  {
    card: Card::of(seed("b", "b"), None),
    rect: { left: 114, top: 0, width: 100, height: 80, },
  },
  {
    card: Card::of(seed("c", "c"), None),
    rect: { left: 228, top: 0, width: 100, height: 120, },
  },
  {
    card: Card::of(seed("w", "w"), None),
    rect: { left: 0, top: 94, width: 214, height: 40, },
  },
  {
    card: Card::of(seed("d", "d"), None),
    rect: { left: 228, top: 134, width: 100, height: 30, },
  },
]

///|
fn moved_to(id : String, direction : Direction) -> String? {
  neighbour(wide_card_under_two, Some(id), direction).map(p => p.card.key)
}

///|
test "arrows follow the packed positions, not the reading order" {
  // Both cards above the wide card lead down into it.
  assert_eq(moved_to("a", Down), Some("w"))
  assert_eq(moved_to("b", Down), Some("w"))
  // Up from the wide card prefers the nearer card above it.
  assert_eq(moved_to("w", Up), Some("b"))
  // Right from the wide card reaches the tall card sharing its row.
  assert_eq(moved_to("w", Right), Some("c"))
  assert_eq(moved_to("a", Up), None)
}

///|
test "at the right edge, Right continues in reading order" {
  assert_eq(moved_to("c", Right), Some("w"))
  assert_eq(moved_to("a", Left), None)
  assert_eq(moved_to("a", Last), Some("d"))
}

///|
test "focus falls back to the first, or is absent when empty" {
  assert_eq(moved_to("z", Right), Some("b"))
  assert_eq(moved_to("c", Left), Some("b"))
  let empty : Array[Placed[String]] = []
  assert_true(neighbour(empty, None, First) is None)
}

///|
test "card keys move focus only without modifiers or composition" {
  let press = fn(key : String) -> KeyPress {
    { key, modified: false, composing: false, }
  }
  assert_true(card_key_action(press("ArrowDown")) is MoveFocus(Down))
  assert_true(card_key_action(press("/")) is FocusSearch)
  assert_true(card_key_action(press("Enter")) is LetBrowserHandle)
  assert_true(
    card_key_action({ ..press("n"), modified: true, }) is LetBrowserHandle,
  )
  assert_true(
    card_key_action({ ..press("ArrowDown"), composing: true, })
    is LetBrowserHandle,
  )
  assert_false(
    is_leaving_key({ key: "Escape", modified: false, composing: true, }),
  )
}

///|
test "a narrow window still lays out one card" {
  assert_eq(grid_width_of(1232.4), 1232)
  assert_eq(grid_width_of(90.0), MIN_GRID_WIDTH)
}
