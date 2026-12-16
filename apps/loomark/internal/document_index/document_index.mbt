// The Document index: state transitions and their commands. DOM effects are
// requested from `@browser` and `@timeout` as subscriptions and commands,
// such as measuring the grid width and the cards, and moving focus.
//
// The host keeps a `DocumentIndex` in its Model, forwards `Msg` to `update`,
// runs `subscriptions` while the index is drawn, says when another screen
// covers it and when it is shown again with `covered` and `shown`, and tells
// it what happened elsewhere through `listing`, `returned_from`, and
// `removed`. A wait, such as a highlight fading, is a subscription
// that exists only while its state does, so no message arrives for a state
// that is gone.

///|
using @rabbita {type Cmd, type Emit}

///|
/// The narrowest a card column may be; the grid fits as many as it can.
const MIN_COLUMN : Int32 = 250

///|
/// How long the grid width must hold still before cards are measured again.
const RESIZE_SETTLE_MS : Int32 = 150

///|
/// How long a card moved to the front stays highlighted.
const HIGHLIGHT_MS : Int32 = 1200

///|
/// The element ID of the Search field.
const SEARCH_ID : String = "document-index-search"

///|
/// The element ID of the card grid, whose text search matches are painted in.
const GRID_ID : String = "document-index-grid"

///|
/// The name of the CSS highlight that paints search matches.
const MATCH_HIGHLIGHT : String = "document-index-match"

///|
/// The element ID of the empty element laid out like the grid, whose width
/// the grid follows.
const GRID_WIDTH_ID : String = "document-index-grid-width"

///|
/// Whether the grid width is still changing. Cards are measured only once it
/// has held still, so a window drag measures them once rather than per frame.
#derive(Eq)
priv enum GridResize {
  Steady
  /// Waiting for `ResizeSettled`; each width change restarts the wait.
  Resizing
}

///|
/// Whether the index is in front. Covered, it stays laid out but draws
/// nothing new. Chromium closes the open typing undo group whenever any node
/// leaves the document, wherever it is, and measuring cards removes the cards
/// it drew; so measuring behind the Editor would split what the reader types
/// into separate Undo steps. Covered, the index only notes the grid width
/// and loaded faces, and catches up once it is in front again.
#derive(Eq)
priv enum Presence {
  InFront
  Covered
}

///|
#derive(Eq)
struct DocumentIndex[K] {
  presence : Presence
  /// Most recently changed first.
  cards : Array[Card[K]]
  /// Recomputed only when the listing or query changes. With no search this
  /// shares `cards`; neither array is mutated after construction.
  matches : Array[Card[K]]
  /// Where New leads.
  new_href : String
  query : String
  /// Width available to the card grid, once the shell has measured it.
  /// Until then nothing is measured or packed.
  grid_width : Int32?
  resize : GridResize
  /// The card just moved to the front, highlighted for `HIGHLIGHT_MS`.
  highlight : K?
  /// Card heights the shell measured at the current column widths.
  heights : @hashmap.HashMap[CardMeasure, Int32]
  pending : Array[CardMeasure]
  /// The last focused key. The first visible card takes its place when absent.
  focused : K?
  /// The grid on screen, brought up to date after every change.
  grid : CardLayout[K]?
  /// Focus the selected card once drawn, or Search if there is no selection.
  focus_pending : Bool
  announcement : String
}

///|
pub extend DocumentIndex with Eq::{equal, not_equal}

///|
enum Msg[K] {
  GridMeasured(Double)
  /// The grid width has not changed for `RESIZE_SETTLE_MS`.
  ResizeSettled
  CardsMeasured(Array[(CardMeasure, Int32)])
  /// Faces finished loading after startup; measured heights may be stale.
  FontsLoaded
  Searched(String)
  SearchLeft
  /// The search was cleared from the empty result; typing resumes there.
  SearchCleared
  CardKey(CardKeyAction)
  CardFocused(K)
  FocusDone
  /// The card that moved to the front has been highlighted long enough.
  HighlightEnded
}

///|
/// An index listing `seeds`, most recently changed first. Its cards appear
/// once it has measured the grid it draws and the cards in it.
pub fn[K : Eq + Hash] DocumentIndex::DocumentIndex(
  seeds : ArrayView[Seed[K]],
  new_href~ : String,
) -> DocumentIndex[K] {
  let cards = cards_of(seeds, [])
  {
    presence: InFront,
    cards,
    matches: cards,
    new_href,
    query: "",
    grid_width: None,
    resize: Steady,
    highlight: None,
    heights: @hashmap.HashMap([]),
    pending: [],
    focused: None,
    grid: None,
    focus_pending: false,
    announcement: "",
  }
}

///|
fn[K] matching(cards : Array[Card[K]], text : String) -> Array[Card[K]] {
  match @text_search.Query::parse(text) {
    None => cards
    Some(query) => cards.filter(card => query.found_in(card.search_text))
  }
}

///|
fn[K : Eq] selected(index : DocumentIndex[K]) -> Card[K]? {
  guard index.focused is Some(key) else { return index.matches.get(0) }
  index.matches.get(index.matches.search_by(c => c.key == key).unwrap_or(0))
}

///|
/// A held layout can belong to an earlier listing or a different card order.
fn[K] DocumentIndex::held(self : DocumentIndex[K]) -> Bool {
  self.presence is Covered || !self.pending.is_empty()
}

///|
/// A drag or a font change can leave the next measurements outstanding.
/// Search the current listing using the dimensions still on screen.
fn[K] searched(index : DocumentIndex[K], query : String) -> DocumentIndex[K] {
  let matches = matching(index.cards, query)
  let next = { ..index, query, matches, focus_pending: false, }
  guard index.grid is Some(frame) else { return next }
  let visible = if !index.held() && matches.length() == index.cards.length() {
    frame.all
  } else {
    pack_cards(matches, frame.columns, frame.heights)
  }
  { ..next, grid: Some({ ..frame, visible, }), }
}

///|
/// The column grid, once the grid width is known.
fn[K] columns(index : DocumentIndex[K]) -> Columns? {
  index.grid_width.map(grid_width => {
    columns_for(grid_width~, min_column=MIN_COLUMN)
  })
}

///|
/// Plan for the whole listing so a search never needs new measurements.
/// Commit immediately if every drawing is already measured.
fn[K] plan(index : DocumentIndex[K]) -> DocumentIndex[K] {
  guard columns(index) is Some(columns) else { return index }
  let wanted : Set[CardMeasure] = Set([])
  for card in index.cards {
    wanted.insert(card.measure(columns.span_width(1)))
    if may_be_wide(card, columns) {
      wanted.insert(card.measure(columns.span_width(2)))
    }
  }
  // Each retained height consumes one drawing, leaving misses in card order.
  let heights = index.heights.filter((key, _) => wanted.remove_and_check(key))
  settled({ ..index, heights, pending: wanted.to_array(), })
}

///|
/// The cards the shell has to measure now. While the grid width changes,
/// none are, so a window drag measures them once rather than per frame.
fn[K] to_measure(index : DocumentIndex[K]) -> Array[CardMeasure] {
  match (index.presence, index.resize) {
    (InFront, Steady) => index.pending
    (InFront, Resizing) | (Covered, _) => []
  }
}

///|
/// `index` with the grid on screen brought up to date: the visible cards
/// packed once all are measured, otherwise the grid as it was.
fn[K] settled(index : DocumentIndex[K]) -> DocumentIndex[K] {
  guard !index.held() &&
    columns(index) is Some(columns) &&
    !index.cards.is_empty() else {
    return index
  }
  let heights = index.heights
  let all = pack_cards(index.cards, columns, heights)
  let visible = if index.matches.length() == index.cards.length() {
    all
  } else {
    pack_cards(index.matches, columns, heights)
  }
  { ..index, resize: Steady, grid: Some({ all, visible, columns, heights, }), }
}

///|
/// Only a complete grid accounts for the entire measurement cache. Compare
/// drawings in placement order, not keys or change times: the listing can
/// have changed since this grid was drawn. Always bind the latest card data.
fn[K] reuse_layout(
  index : DocumentIndex[K],
  cards : Array[Card[K]],
) -> CardLayout[K]? {
  guard index.grid is Some(frame) &&
    index.pending.is_empty() &&
    columns(index) == Some(frame.columns) &&
    frame.heights == index.heights &&
    frame.all.cards.length() == cards.length() else {
    return None
  }
  for i, card in cards {
    let old = frame.all.cards[i].card
    if card.lead != old.lead || card.japanese != old.japanese {
      return None
    }
  }
  let all = {
    ..frame.all,
    cards: frame.all.cards.mapi((i, p) => { ..p, card: cards[i], }),
  }
  Some({ ..frame, all, visible: all, })
}

///|
fn[K : Eq + Hash] relisted(
  index : DocumentIndex[K],
  cards : Array[Card[K]],
) -> DocumentIndex[K] {
  let updated = { ..index, cards, matches: matching(cards, index.query), }
  // A covered listing catches up on `shown` or `returned_from`. Its last
  // measurement plan still describes the grid, not this new listing.
  guard index.presence is InFront else { return updated }
  if updated.matches.length() == cards.length() &&
    reuse_layout(index, cards) is Some(grid) {
    return { ..updated, grid: Some(grid), }
  }
  plan_listing(updated)
}

///|
/// A listing may have changed while covered or while measurements were in flight.
fn[K : Eq + Hash] plan_listing(index : DocumentIndex[K]) -> DocumentIndex[K] {
  let next = plan(index)
  if next.cards.is_empty() {
    return { ..next, grid: None, }
  }
  guard !next.pending.is_empty() && index.grid is Some(frame) else {
    return next
  }
  // Hold only the drawing still. Membership and available actions are live.
  let live : Map[K, Card[K]] = Map([])
  for card in next.matches {
    live[card.key] = card
  }
  let kept = frame.visible.cards.filter_map(placed => {
    guard live.get(placed.card.key) is Some(card) else { return None }
    Some({
      ..placed,
      card: {
        ..placed.card,
        href: card.href,
        notice: card.notice,
        actions: card.actions,
      },
    })
  })
  let visible = { ..frame.visible, cards: kept, }
  { ..next, grid: Some({ ..frame, visible, }), }
}

///|
fn[K : Show] card_dom_id(key : K) -> String {
  "card-\{key}"
}

///|
/// The element ID of the trash button on the card of `key`, where focus
/// returns when its Delete confirmation is cancelled.
pub fn[K : Show] card_delete_dom_id(key : K) -> String {
  "card-delete-\{key}"
}

///|
fn[K] derived_name(card : Card[K]) -> String {
  match @document_lead.derive_name(card.text) {
    "" => "Unnamed document"
    name => name
  }
}

///|
/// The index listing `seeds` instead, with focus left as it is.
pub fn[K : Eq + Hash] DocumentIndex::listing(
  self : DocumentIndex[K],
  seeds : ArrayView[Seed[K]],
) -> DocumentIndex[K] {
  let cards = cards_of(seeds, self.cards)
  if cards == self.cards {
    self
  } else {
    relisted(self, cards)
  }
}

///|
/// The index covered by another screen, such as the Editor, until `shown`.
pub fn[K] DocumentIndex::covered(self : DocumentIndex[K]) -> DocumentIndex[K] {
  { ..self, presence: Covered, }
}

///|
/// The index in front, catching up with what changed while it was covered. A
/// width that changed then is no window drag, so its cards are measured now
/// rather than after the wait for a drag to end.
pub fn[K : Eq + Hash] DocumentIndex::shown(
  self : DocumentIndex[K],
) -> DocumentIndex[K] {
  match self.presence {
    InFront => self
    Covered => plan_listing({ ..self, presence: InFront, resize: Steady, })
  }
}

///|
/// Focus the Tab stop, or Search when no card matches.
fn[K : Eq] DocumentIndex::return_focus(
  self : DocumentIndex[K],
) -> DocumentIndex[K] {
  { ..self, focused: selected(self).map(c => c.key), focus_pending: true, }
}

///|
/// The index shown again after the document of `key` was open, now listing
/// `seeds`. Only announce a move if the edited card still matches the search
/// and occupies the first position. Otherwise keep the search intact.
pub fn[K : Eq + Hash] DocumentIndex::returned_from(
  self : DocumentIndex[K],
  seeds : ArrayView[Seed[K]],
  key~ : K,
) -> DocumentIndex[K] {
  let index = relisted(
    {
      ..self,
      presence: InFront,
      resize: Steady,
      // An untouched New document leaves no card to take focus.
      focused: if seeds.any(seed => seed.key == key) {
        Some(key)
      } else {
        self.focused
      },
      highlight: None,
      announcement: "",
    },
    cards_of(seeds, self.cards),
  ).return_focus()
  guard index.matches.get(0) is Some(card) &&
    card.key == key &&
    !self.cards.any(c => c.key == key && c.changed_at == card.changed_at) else {
    return index
  }
  {
    ..index,
    highlight: Some(key),
    announcement: "Moved to first: \{derived_name(card)}",
  }
}

///|
/// The index after the document of `key` left it, now listing `seeds`. Focus
/// moves to the card that holds its place in reading order, the previous one
/// when it was last, or Search when no card remains.
pub fn[K : Eq + Hash] DocumentIndex::removed(
  self : DocumentIndex[K],
  seeds : ArrayView[Seed[K]],
  key~ : K,
  announcement~ : String,
) -> DocumentIndex[K] {
  let at = self.matches.search_by(c => c.key == key)
  let index = { ..relisted(self, cards_of(seeds, self.cards)), announcement, }
  guard at is Some(at) else { return index }
  let focused = index.matches
    .get(at.min(index.matches.length() - 1))
    .map(c => c.key)
  { ..index, focused, focus_pending: true, }
}

///|
/// Arrows follow the cards as they are shown: the packed grid on screen.
fn[K : Eq] move_focus(
  index : DocumentIndex[K],
  direction : Direction,
) -> DocumentIndex[K] {
  guard index.grid is Some(layout) &&
    neighbour(layout.visible.cards, index.focused, direction) is Some(next) else {
    return index
  }
  { ..index, focused: Some(next.card.key), focus_pending: true, }
}

///|
/// Focus changes follow the packed grid without changing its geometry.
pub fn[K : Eq] DocumentIndex::update(
  self : DocumentIndex[K],
  msg : Msg[K],
  on_new~ : Cmd,
) -> (DocumentIndex[K], Cmd) {
  let index = self
  match msg {
    GridMeasured(measured) =>
      match grid_width_of(measured) {
        width if Some(width) == index.grid_width => (index, @cmd.none)
        // With nothing measured, such as at first, nothing waits for a drag.
        width if index.heights.length() == 0 =>
          (plan({ ..index, grid_width: Some(width), }), @cmd.none)
        width => {
          let next = { ..index, grid_width: Some(width), resize: Resizing, }
          // Compare with the grid on screen, not the previous drag event.
          // A new column count can reuse the same measured card widths.
          guard index.presence is InFront && index.grid is Some(layout) else {
            return (next, @cmd.none)
          }
          let shown = layout.columns
          let target = columns_for(grid_width=width, min_column=MIN_COLUMN)
          guard target.width == shown.width && target.count != shown.count else {
            return (next, @cmd.none)
          }
          // Crossing into three columns can introduce a new wide span.
          (plan(next), @cmd.none)
        }
      }
    ResizeSettled => (plan({ ..index, resize: Steady, }), @cmd.none)
    CardsMeasured(measured) => {
      // The browser returns the entire layer in order, never a partial batch.
      guard !measured.is_empty() &&
        measured.map(pair => pair.0) == to_measure(index) else {
        return (index, @cmd.none)
      }
      let heights = measured.fold(init=index.heights, (h, pair) => {
        h.insert(pair.0, pair.1)
      })
      (settled({ ..index, heights, pending: [], }), @cmd.none)
    }
    // Every card is measured again; the grid on screen stays until then.
    FontsLoaded =>
      (plan({ ..index, heights: @hashmap.HashMap([]), }), @cmd.none)
    Searched(query) => (searched(index, query), @cmd.none)
    SearchLeft =>
      match index.query {
        "" => (index.return_focus(), @cmd.none)
        _ => (searched(index, ""), @cmd.none)
      }
    SearchCleared =>
      (searched(index, ""), @browser.focus_after_render(SEARCH_ID))
    // Focus moves after the next render; a key pressed before then still
    // starts from the card the index already chose.
    CardKey(MoveFocus(direction)) => (move_focus(index, direction), @cmd.none)
    CardKey(FocusSearch) => (index, @browser.focus_after_render(SEARCH_ID))
    CardKey(OpenNewDocument) => (index, on_new)
    CardKey(LetBrowserHandle) => (index, @cmd.none)
    CardFocused(key) =>
      ({ ..index, focused: Some(key), focus_pending: false, }, @cmd.none)
    FocusDone => ({ ..index, focus_pending: false, }, @cmd.none)
    HighlightEnded => ({ ..index, highlight: None, }, @cmd.none)
  }
}

///|
/// Only the frame on screen knows which matches have been measured.
fn[K : Eq] tab_stop(index : DocumentIndex[K]) -> K? {
  guard index.grid is Some(layout) else { return None }
  let cards = layout.visible.cards
  cards.get(focus_at(cards, index.focused)).map(p => p.card.key)
}

///|
/// What the index waits for while it is drawn. Covered, it only notes the
/// grid width and faces that finish loading. `fonts` is the document's font
/// face set, which reports faces that finish loading.
pub fn[K : Eq + Show] DocumentIndex::subscriptions(
  self : DocumentIndex[K],
  fonts : @dom.EventTarget,
  emit : Emit[Msg[K]],
) -> @sub.Sub {
  let noted = @sub.batch([
    @browser.rendered_width(GRID_WIDTH_ID, width => emit(GridMeasured(width))),
    @browser.fonts_loaded(fonts, emit(FontsLoaded)),
  ])
  guard self.presence is InFront else { noted }
  let selected = tab_stop(self)
  @sub.batch([
    noted,
    @browser.roving_tab_pair(
      GRID_ID,
      selected.map(key => (card_dom_id(key), card_delete_dom_id(key))),
    ),
    match self.resize {
      Steady => @sub.none
      // Keyed by the width, so each change restarts the wait.
      Resizing =>
        @timeout.after(
          "document-index.resize-settled(\{self.grid_width.unwrap_or(0)})",
          RESIZE_SETTLE_MS,
          emit(ResizeSettled),
        )
    },
    match (self.focus_pending, self.focused) {
      (true, None) => @browser.focus_when_drawn(SEARCH_ID, emit(FocusDone))
      (true, Some(key)) if selected == self.focused =>
        @browser.focus_when_drawn(card_dom_id(key), emit(FocusDone))
      _ => @sub.none
    },
    match @text_search.Query::parse(self.query) {
      None => @sub.none
      Some(query) =>
        @browser.highlight_occurrences(MATCH_HIGHLIGHT, GRID_ID, query)
    },
    match self.highlight {
      None => @sub.none
      Some(key) =>
        @timeout.after(
          "document-index.highlight(\{key})",
          HIGHLIGHT_MS,
          emit(HighlightEnded),
        )
    },
    match to_measure(self) {
      [] => @sub.none
      measures =>
        @browser.rendered_heights(
          "document-index.cards(\{measures.hash()})",
          "card-measure",
          measures,
          measured => emit(CardsMeasured(measured)),
        )
    },
  ])
}
