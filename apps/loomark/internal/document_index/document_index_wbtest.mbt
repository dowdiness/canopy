///|
fn seed(key : String, text : String) -> Seed[String] {
  {
    key,
    href: "#/n/\{key}",
    text,
    changed_at: 0.0,
    status: Saved,
    deletion: Available(ThisBrowser),
    opening: Idle,
  }
}

///|
/// Three documents, most recently changed first.
let alpha_beta_gamma : Array[Seed[String]] = [
  seed("a", "# Alpha"),
  seed("b", "# Beta"),
  seed("c", "# Gamma"),
]

///|
fn three_cards() -> DocumentIndex[String] {
  step(
    DocumentIndex(alpha_beta_gamma[:], new_href="#/new"),
    GridMeasured(1232.0),
  )
}

///|
fn step(
  index : DocumentIndex[String],
  msg : Msg[String],
) -> DocumentIndex[String] {
  index.update(msg, on_new=@cmd.none).0
}

///|
/// The shell reports every card it was asked to measure as `height` tall.
fn measured(
  index : DocumentIndex[String],
  height : Int32,
) -> DocumentIndex[String] {
  step(index, CardsMeasured(index.pending.map(request => (request, height))))
}

///|
/// The cards on screen in reading order, as key and text.
fn shown(grid : CardLayout[String]?) -> Array[(String, String)] {
  match grid {
    Some(layout) =>
      layout.visible.cards.map(card => (card.card.key, card.card.text))
    None => []
  }
}

///|
test "a document returned to unchanged keeps its place and announces nothing" {
  let back = measured(three_cards(), 50).returned_from(
    alpha_beta_gamma[:],
    key="b",
  )
  assert_eq(shown(back.grid).map(card => card.0), ["a", "b", "c"])
  assert_true(back.focus_pending)
  assert_eq(back.focused, Some("b"))
  assert_eq(back.highlight, None)
  assert_eq(back.announcement, "")
}

///|
test "a changed document moves to the front, highlighted for a moment" {
  let back = measured(three_cards(), 50).returned_from(
    [
      { ..seed("c", "# Gamma, revised"), changed_at: 1.0, },
      seed("a", "# Alpha"),
      seed("b", "# Beta"),
    ],
    key="c",
  )
  assert_true(back.focus_pending)
  assert_eq(back.focused, Some("c"))
  assert_eq(back.highlight, Some("c"))
  assert_eq(back.announcement, "Moved to first: Gamma, revised")
  assert_eq(step(back, HighlightEnded).highlight, None)
}

///|
test "a newer document arriving during editing prevents a false move announcement" {
  let old = measured(three_cards(), 50)
  let back = old
    .covered()
    .returned_from(
      [
        { ..seed("z", "# Newer"), changed_at: 2.0, },
        { ..seed("c", "# Revised"), changed_at: 1.0, },
        ..alpha_beta_gamma[:2],
      ],
      key="c",
    )
  assert_eq(back.focused, Some("c"))
  assert_true(back.focus_pending)
  assert_eq(back.highlight, None)
  assert_eq(back.announcement, "")
  assert_false(step(back, Searched("Newer")).focus_pending)
}

///|
test "a document changed back to its text still moves to the front" {
  // Its text settles after the change, so only the Change time tells; the
  // index orders by it, so the card moves and must be announced.
  let back = measured(three_cards(), 50).returned_from(
    [
      { ..seed("c", "# Gamma"), changed_at: 1.0, },
      seed("a", "# Alpha"),
      seed("b", "# Beta"),
    ],
    key="c",
  )
  assert_eq(back.highlight, Some("c"))
  assert_eq(back.announcement, "Moved to first: Gamma")
}

///|
test "a changed document is shown as it was until its new text is measured" {
  let back = measured(three_cards(), 50).returned_from(
    [
      { ..seed("c", "# Gamma, revised"), changed_at: 1.0, },
      seed("a", "# Alpha"),
      seed("b", "# Beta"),
    ],
    key="c",
  )
  assert_eq(shown(back.grid)[2], ("c", "# Gamma"))
  // DOM order has already changed, while arrow keys follow the old positions.
  let slots = card_slots(back)
  assert_eq(slots.map(s => s.card.key).to_array(), ["c", "a", "b"])
  assert_eq(tab_stop(back), Some("c"))
  assert_true(slots.iter().all(s => s.rect is Some(_)))
  assert_eq(step(back, CardKey(MoveFocus(Left))).focused, Some("b"))
  assert_eq(back.pending.map(request => request.lead.primary()), [
    "Gamma, revised",
  ])
  assert_eq(shown(measured(back, 70).grid)[0], ("c", "# Gamma, revised"))
}

///|
test "a new document is focused once its card is measured" {
  let back = measured(three_cards(), 50).returned_from(
    [seed("n4", "Idea"), ..alpha_beta_gamma],
    key="n4",
  )
  assert_true(back.focus_pending)
  assert_eq(back.focused, Some("n4"))
  assert_eq(back.highlight, Some("n4"))
  // Its card is not drawn yet, so nothing may try to focus it.
  assert_true(tab_stop(back) != back.focused)
  let drawn = measured(back, 60)
  assert_eq(tab_stop(drawn), drawn.focused)
  assert_false(step(drawn, CardFocused("n4")).focus_pending)
}

///|
test "focus moves to the card in a removed card's place, or the one before" {
  let index = measured(three_cards(), 50)
  let middle = index.removed(
    [seed("a", "# Alpha"), seed("c", "# Gamma")],
    key="b",
    announcement="Removed empty document",
  )
  assert_true(middle.focus_pending)
  assert_eq(middle.focused, Some("c"))
  assert_eq(middle.announcement, "Removed empty document")
  assert_eq(shown(middle.grid).map(card => card.0), ["a", "c"])
  let last = index.removed(
    [seed("a", "# Alpha"), seed("b", "# Beta")],
    key="c",
    announcement="",
  )
  assert_true(last.focus_pending)
  assert_eq(last.focused, Some("b"))
  // With no card left, focus goes to Search.
  let none = measured(
    step(
      DocumentIndex([seed("a", "# Alpha")][:], new_href="#/new"),
      GridMeasured(1232.0),
    ),
    50,
  ).removed([][:], key="a", announcement="")
  assert_true(none.focus_pending)
  assert_eq(none.focused, None)
  assert_true(selected(none) is None)
  assert_true(none.grid is None)
}

///|
test "measurements follow listed text, including shared and filtered wide cards" {
  let wide = "```\nabcdefghijklmnopqrstuvwxyz0123456789abcdefghij\n```"
  let seeds = [seed("a", wide), seed("b", wide), seed("c", "# Gamma")]
  let initial = step(
    DocumentIndex(seeds[:], new_href="#/new"),
    GridMeasured(1232.0),
  )
  let requests = initial.pending
  assert_eq(requests.length(), 3)
  let filtered = step(measured(initial, 50), Searched("Gamma"))
  let remaining = filtered.removed(seeds[1:], key="a", announcement="")
  assert_eq(remaining.heights.length(), 3)
  assert_true(remaining.pending.is_empty())
  let edited = remaining.returned_from([seed("b", "new"), seeds[2]], key="b")
  assert_eq(edited.heights.length(), 1)
  assert_eq(edited.pending.length(), 1)
  let fresh = measured(edited, 60).listing(seeds[2:])
  assert_eq(fresh.heights.length(), 1)
  assert_true(fresh.pending.is_empty())
  let late = step(fresh, CardsMeasured([(requests[0], 50)]))
  assert_eq(late.heights.length(), 1)
  assert_eq(late.listing([]).heights.length(), 0)
}

///|
test "height follows the drawing, search follows the whole text" {
  let prefix = "# Excerpt\n\n" + "ab".repeat(100)
  let first = step(
    DocumentIndex([seed("a", prefix + "blue")], new_href="#/new"),
    GridMeasured(1232.0),
  )
  let second = measured(first, 50).listing([seed("a", prefix + "green")])
  assert_true(to_measure(second).is_empty())
  assert_true(selected(step(second, Searched("blue"))) is None)
  assert_true(selected(step(second, Searched("green"))) is Some(_))
  let ja = second.listing([seed("a", prefix + "かな")])
  assert_eq(ja.cards[0].lead, second.cards[0].lead)
  assert_eq(to_measure(ja).length(), 1)
  let stale = step(ja, CardsMeasured([(first.pending[0], 19)]))
  assert_true(stale == ja)
}

///|
test "only the complete active layer can populate the height cache" {
  let initial = three_cards()
  let batch = CardsMeasured(initial.pending.map(key => (key, 19)))
  let hidden = initial.covered()
  assert_true(step(hidden, batch) == hidden)
  let reordered = initial.listing(alpha_beta_gamma.rev())
  assert_true(step(reordered, batch) == reordered)
  let resized = step(initial, GridMeasured(500.0))
  assert_true(step(resized, batch) == resized)
  let partial = CardsMeasured([(resized.pending[0], 19)])
  assert_true(step(resized, partial) == resized)
  let drawn = measured(resized, 70)
  assert_eq(drawn.heights.length(), 3)
  assert_true(drawn.pending.is_empty())
}

///|
fn card_slots(
  index : DocumentIndex[String],
) -> @vector.Vector[CardSlot[String]] {
  slots_for(slot_inputs(index))
}

///|
test "search overrides just the matches and focus never changes slot inputs" {
  let index = measured(three_cards(), 50)
  let ordinary = card_slots(index)
  let beta = step(index, Searched("Beta"))
  let filtered = card_slots(beta)
  let cleared = step(beta, Searched(""))
  assert_true(
    physical_equal(index.grid.unwrap().visible, cleared.grid.unwrap().visible),
  )
  assert_true(filtered[0] == ordinary[0] && filtered[2] == ordinary[2])
  assert_true(filtered[1].hit && filtered[1].rect == ordinary[0].rect)
  assert_true(slot_inputs(step(beta, CardFocused("b"))) == slot_inputs(beta))
  assert_true(card_slots(step(index, Searched("a"))) == ordinary)
  assert_true(card_slots(step(beta, Searched("missing"))) == ordinary)
}

///|
test "slots start with the first pack and survive a search with no matches" {
  let initial = three_cards()
  assert_eq(card_slots(initial).length(), 0)
  let packed = measured(initial, 50)
  assert_eq(card_slots(packed).length(), 3)
  assert_eq(card_slots(step(packed, Searched("missing"))).length(), 3)
}

///|
test "unchanged documents keep their parsed leads" {
  let index = three_cards()
  let relisted = index.listing([
    seed("b", "# Beta"),
    seed("a", "# Alpha, again"),
    seed("c", "# Gamma"),
  ])
  assert_true(physical_equal(relisted.cards[0].lead, index.cards[1].lead))
  assert_false(physical_equal(relisted.cards[1].lead, index.cards[0].lead))
  assert_eq(
    relisted.cards[1].search_text,
    @text_search.Searchable::of("# Alpha, again"),
  )
}

///|
test "a card says what its document is doing, deletion first" {
  let notice = (seed : Seed[String]) => Card::of(seed, None).notice
  let unsaved = { ..seed("a", "# Alpha"), status: Unsaved, }
  assert_true(notice(seed("a", "# Alpha")) is Quiet)
  assert_true(notice(unsaved) is NotSaved)
  assert_true(
    notice({ ..unsaved, opening: Loading, }) is Progress("Loading document"),
  )
  assert_true(
    notice({ ..unsaved, opening: Retryable, }) is Problem("Retry opening"),
  )
  assert_true(
    notice({ ..unsaved, opening: Loading, deletion: Pending, })
    is Progress("Deleting"),
  )
  assert_true(
    notice({ ..unsaved, deletion: Failed(AllDevices), })
    is Problem("Delete failed"),
  )
}

///|
test "a card being deleted stays in place and cannot be chosen or deleted again" {
  let packed = measured(three_cards(), 50)
  let pending = packed.listing([
    seed("a", "# Alpha"),
    { ..seed("b", "# Beta"), deletion: Pending, },
    seed("c", "# Gamma"),
  ])
  assert_true(pending.cards[1].actions is Neither)
  assert_true(
    Card::of({ ..seed("b", "# Beta"), deletion: Blocked, }, None).actions
    is ChooseOnly,
  )
  assert_true(
    Card::of({ ..seed("b", "# Beta"), deletion: Failed(ThisBrowser), }, None).actions
    is ChooseOrDelete,
  )
  // States are drawn over cards, so nothing is measured again and every
  // card keeps its slot.
  assert_true(to_measure(pending).is_empty())
  guard (packed.grid, pending.grid) is (Some(before), Some(after)) else {
    fail("expected both grids packed")
  }
  assert_true(
    after.visible.cards.map(card => card.rect) ==
    before.visible.cards.map(card => card.rect),
  )
}

///|
test "Escape in search clears it before it leaves" {
  let searching = step(three_cards(), Searched("beta"))
  let cleared = step(searching, SearchLeft)
  assert_eq(cleared.query, "")
  // A second Escape leaves the search for the focused card.
  let left = step(cleared, SearchLeft)
  assert_eq(left.query, "")
  assert_true(left.focus_pending)
  assert_eq(left.focused, Some("a"))
}

///|
test "arrows follow the grid on screen" {
  let packed = step(measured(three_cards(), 50), CardFocused("a"))
  let moved = step(packed, CardKey(MoveFocus(Right)))
  assert_eq(moved.focused, Some("b"))
  assert_true(moved.focus_pending)
  let removed = moved.removed(
    [alpha_beta_gamma[0], alpha_beta_gamma[2]],
    key="b",
    announcement="Deleted",
  )
  assert_eq(removed.focused, Some("c"))
  assert_true(removed.focus_pending)
  // Before the grid is measured there is nothing to move along.
  assert_eq(
    step(step(three_cards(), CardFocused("a")), CardKey(MoveFocus(Right))).focused,
    Some("a"),
  )
}

///|
test "the focus follows the search when the focused card is filtered out" {
  let index = step(step(three_cards(), CardFocused("a")), Searched("gamma"))
  guard selected(index) is Some(card) else { fail("expected gamma to match") }
  assert_eq(card.key, "c")
  assert_true(selected(step(index, Searched("zzz"))) is None)
}

///|
test "the grid appears once every card is measured, and search does not wait" {
  let index = three_cards()
  assert_true(index.grid is None)
  assert_eq(to_measure(index).map(request => request.lead.primary()), [
    "Alpha", "Beta", "Gamma",
  ])
  let packed = measured(index, 50)
  assert_true(to_measure(packed).is_empty())
  assert_eq(shown(packed.grid).map(card => card.0), ["a", "b", "c"])
  // Search is case-insensitive and needs no new measurements.
  let searched = step(packed, Searched("BETA"))
  assert_true(to_measure(searched).is_empty())
  assert_eq(shown(searched.grid), [("b", "# Beta")])
}

///|
test "a resize that reuses card widths updates keyboard neighbours immediately" {
  let seeds = alpha_beta_gamma + [seed("d", "# Delta")]
  let initial = DocumentIndex(seeds[:], new_href="#/new")
  let packed = measured(step(initial, GridMeasured(1232.0)), 50)
  // Four 297px columns become three, even if a drag passed another width.
  for before in [packed, step(packed, GridMeasured(1000.0))] {
    let resized = step(before, GridMeasured(919.0))
    assert_eq(step(resized, CardKey(MoveFocus(Down))).focused, Some("d"))
    assert_true(resized.resize is Steady)
    assert_true(to_measure(resized).is_empty())
  }
}

///|
test "a newly eligible wide span still waits for the resize to settle" {
  let wide = seed(
    "wide", "```\nabcdefghijklmnopqrstuvwxyz0123456789abcdefghij\n```",
  )
  let initial = DocumentIndex([wide], new_href="#/new")
  let packed = measured(step(initial, GridMeasured(608.0)), 50)
  let dragging = step(packed, GridMeasured(919.0))
  assert_true(dragging.grid == packed.grid)
  assert_true(to_measure(dragging).is_empty())
  assert_eq(to_measure(step(dragging, ResizeSettled)).map(m => m.width), [608])
}

///|
test "cards are measured once the width holds still, and the grid stays until then" {
  let packed = measured(three_cards(), 50)
  // A drag: while the width changes, nothing is measured.
  let dragging = step(step(packed, GridMeasured(600.0)), GridMeasured(500.0))
  assert_true(dragging.resize is Resizing)
  assert_true(to_measure(dragging).is_empty())
  assert_true(dragging.grid == packed.grid)
  // Once it holds still, the cards at 500px are measured.
  let settled = step(dragging, ResizeSettled)
  assert_true(settled.resize is Steady)
  assert_true(to_measure(settled).length() > 0)
  assert_true(settled.grid == packed.grid)
  guard measured(settled, 50).grid is Some(layout) else {
    fail("expected the grid at the new width")
  }
  assert_eq(layout.columns.span_width(layout.columns.count), 500)
  // The same width again is not a resize.
  assert_true(step(packed, GridMeasured(1232.0)) == packed)
}

///|
test "a width changed while covered is measured as soon as the index returns" {
  let packed = measured(three_cards(), 50)
  let covered = step(packed.covered(), GridMeasured(500.0))
  assert_true(to_measure(covered).is_empty())
  assert_true(covered.grid == packed.grid)
  let back = covered.returned_from(alpha_beta_gamma[:], key="b")
  assert_true(to_measure(back).length() > 0)
  guard measured(back, 50).grid is Some(layout) else {
    fail("expected the grid at the new width")
  }
  assert_eq(layout.columns.span_width(layout.columns.count), 500)
}

///|
test "faces loaded while covered are measured only once the index is shown" {
  let packed = measured(three_cards(), 50)
  let covered = step(packed.covered(), FontsLoaded)
  assert_true(to_measure(covered).is_empty())
  assert_true(covered.grid == packed.grid)
  let back = covered.shown()
  assert_true(to_measure(back).length() > 0)
  assert_true(back.grid == packed.grid)
}

///|
test "loaded fonts make every card measured again, keeping the grid until then" {
  let packed = measured(three_cards(), 50)
  let reloaded = step(packed, FontsLoaded)
  assert_true(reloaded.grid == packed.grid)
  assert_eq(reloaded.pending.length(), three_cards().pending.length())
  guard measured(reloaded, 80).grid is Some(layout) else {
    fail("expected the grid packed again")
  }
  assert_eq(layout.visible.cards[0].rect.height, 80)
}

///|
test "delete moves focus to next match across a hidden card" {
  let items = [
    seed("a", "# Alpha"),
    seed("b", "# Beta"),
    seed("c", "# Charlie"),
  ]
  let ready = step(
    measured(three_cards().listing(items[:]), 50),
    Searched("ha"),
  )
  let next = ready.removed(items[1:], key="a", announcement="deleted")
  assert_true(next.focus_pending)
  assert_eq(next.focused, Some("c"))
  let filtered = step(ready, Searched("Charlie"))
  let hidden = filtered.removed(items[1:], key="a", announcement="deleted")
  assert_false(hidden.focus_pending)
}

///|
test "search follows the query during drag, measurement and font invalidation" {
  let ready = step(measured(three_cards(), 50), Searched("Alpha"))
  let drag = step(ready, GridMeasured(600.0))
  for pending in [drag, step(drag, ResizeSettled), step(ready, FontsLoaded)] {
    let beta = step(pending, Searched("Beta"))
    assert_eq(shown(beta.grid), [("b", "# Beta")])
    let none = step(beta, Searched("xxx"))
    assert_eq(shown(none.grid), [])
    let all = step(none, SearchCleared)
    assert_eq(shown(all.grid).length(), 3)
    let moved = step(all, CardKey(MoveFocus(Right)))
    assert_eq(moved.focused, Some("b"))
    assert_true(physical_equal(moved.grid, all.grid))
    assert_true(physical_equal(moved.matches, all.matches))
  }
}

///|
test "while waiting for fonts, deletion leaves one tab stop and no phantom neighbour" {
  let ready = step(measured(three_cards(), 50), FontsLoaded)
  let next = ready.removed(
    alpha_beta_gamma[1:],
    key="a",
    announcement="deleted",
  )
  assert_eq(step(next, CardKey(MoveFocus(Left))).focused, Some("b"))
  assert_eq(tab_stop(next), Some("b"))
  let pending = next.listing([
    { ..seed("b", "# Beta"), deletion: Pending, },
    seed("c", "# Gamma"),
  ])
  assert_true(card_slots(pending)[0].card.actions is Neither)
}

///|
test "a card that stops matching disappears while another awaits measurement" {
  let ready = step(measured(three_cards(), 50), Searched("a"))
  let changed = ready.listing([
    seed("a", "# New"),
    seed("b", "# Beta"),
    seed("c", "# Gamma changed"),
  ])
  assert_eq(shown(changed.grid), [("b", "# Beta"), ("c", "# Gamma")])
  assert_eq(shown(measured(changed, 70).grid), [
    ("b", "# Beta"),
    ("c", "# Gamma changed"),
  ])
}

///|
test "return compares drawings with the frame, not a listing changed while covered" {
  let initial = three_cards()
  let old = step(
    initial,
    CardsMeasured(initial.pending.mapi((i, m) => (m, 31 + i * 23))),
  )
  let reversed = alpha_beta_gamma.rev()
  let hidden = old.covered().listing(reversed[:])
  assert_eq(card_slots(hidden).map(s => s.rect.unwrap().height).to_array(), [
    77, 54, 31,
  ])
  let back = hidden.returned_from(reversed[:], key="b")
  guard back.grid is Some(frame) else { fail("expected a packed grid") }
  assert_eq(frame.visible.cards.map(p => p.rect.height), [77, 54, 31])
}

///|
test "identical drawings reuse rectangles but bind the new document and its actions" {
  let old = measured(three_cards(), 50)
  let replacement = { ..seed("d", "# Alpha"), deletion: Pending, }
  let back = old
    .covered()
    .returned_from([replacement, ..alpha_beta_gamma[1:]], key="d")
  guard (old.grid, back.grid) is (Some(before), Some(after)) else {
    fail("expected packed grids")
  }
  let first = after.visible.cards[0]
  assert_true(physical_equal(before.visible.cards[0].rect, first.rect))
  assert_eq(first.card.key, "d")
  assert_eq(first.card.href, replacement.href)
  assert_true(first.card.actions is Neither)
  assert_true(back.focus_pending)
  assert_eq(back.focused, Some("d"))
}
