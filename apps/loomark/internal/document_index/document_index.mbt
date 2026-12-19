///|
using @browser {type KeyPress}

///|
using @rabbita {type Cmd, type Emit}

///|
const MIN_COLUMN : Int32 = 250

///|
const MIN_GRID_WIDTH : Int32 = 160

///|
const GAP : Int32 = 14

///|
const FALLBACK_GAP : Int32 = 60

///|
const RESIZE_SETTLE_MS : Int32 = 150

///|
const HIGHLIGHT_MS : Int32 = 1200

///|
const SEARCH_ID : String = "document-index-search"

///|
const GRID_ID : String = "document-index-grid"

///|
const MATCH_HIGHLIGHT : String = "document-index-match"

///|
const GRID_WIDTH_ID : String = "document-index-grid-width"

///|
#derive(Eq)
pub(all) struct Seed[K] {
  key : K
  href : String
  text : String
  changed_at : Double
  status : @recent_documents.RowStatus
  deletion : @recent_documents.DeletionAvailability
  opening : OpeningStatus
}

///|
#derive(Eq)
pub(all) enum OpeningStatus {
  Idle
  Loading
  Retryable
}

///|
#derive(Eq, Hash)
priv enum Notice {
  Quiet
  NotSaved
  Progress(String)
  Problem(String)
}

///|
#derive(Eq, Hash)
priv enum Actions {
  ChooseOrDelete
  ChooseOnly
  Neither
}

///|
priv enum Direction {
  Up
  Down
  Left
  Right
  First
  Last
}

///|
priv enum CardKeyAction {
  MoveFocus(Direction)
  FocusSearch
  OpenNewDocument
  LetBrowserHandle
}

///|
#derive(Eq)
priv enum GridResize {
  Steady
  Resizing
}

///|
#derive(Eq)
priv enum Presence {
  InFront
  Covered
}

///|
#derive(Eq, Hash)
priv struct CardRect {
  left : Int32
  top : Int32
  width : Int32
  height : Int32
}

///|
fn CardRect::right(self : CardRect) -> Int32 {
  self.left + self.width
}

///|
fn CardRect::bottom(self : CardRect) -> Int32 {
  self.top + self.height
}

///|
#derive(Eq, Hash)
priv struct Card[K] {
  key : K
  href : String
  text : String
  changed_at : Double
  lead : @document_lead.DocumentLead
  japanese : Bool
  search_text : @text_search.Searchable
  notice : Notice
  actions : Actions
}

///|
#derive(Eq)
priv struct Columns {
  count : Int32
  width : Int32
}

///|
#derive(Eq, Hash)
priv struct CardMeasure {
  width : Int32
  lead : @document_lead.DocumentLead
  japanese : Bool
}

///|
#derive(Eq)
priv struct Placed[K] {
  card : Card[K]
  rect : CardRect
}

///|
#derive(Eq)
priv struct Packed[K] {
  cards : Array[Placed[K]]
  height : Int32
}

///|
#derive(Eq)
priv struct CardLayout[K] {
  all : Packed[K]
  visible : Packed[K]
  columns : Columns
  heights : @hashmap.HashMap[CardMeasure, Int32]
}

///|
#derive(Eq)
struct DocumentIndex[K] {
  presence : Presence
  cards : Array[Card[K]]
  matches : Array[Card[K]]
  new_href : String
  query : String
  grid_width : Int32?
  resize : GridResize
  highlight : K?
  heights : @hashmap.HashMap[CardMeasure, Int32]
  pending : Array[CardMeasure]
  focused : K?
  grid : CardLayout[K]?
  focus_pending : Bool
  announcement : String
}

///|
enum Msg[K] {
  GridMeasured(Double)
  ResizeSettled
  CardsMeasured(Array[(CardMeasure, Int32)])
  FontsLoaded
  Searched(String)
  SearchLeft
  SearchCleared
  CardKey(CardKeyAction)
  CardFocused(K)
  FocusDone
  HighlightEnded
}

///|
fn card_key_action(press : KeyPress) -> CardKeyAction {
  guard !press.modified && !press.composing else { LetBrowserHandle }
  match press.key {
    "ArrowUp" => MoveFocus(Up)
    "ArrowDown" => MoveFocus(Down)
    "ArrowLeft" => MoveFocus(Left)
    "ArrowRight" => MoveFocus(Right)
    "Home" => MoveFocus(First)
    "End" => MoveFocus(Last)
    "/" => FocusSearch
    "n" | "N" => OpenNewDocument
    _ => LetBrowserHandle
  }
}

///|
fn CardKeyAction::replaces_default(self : CardKeyAction) -> Bool {
  !(self is LetBrowserHandle)
}

///|
fn is_leaving_key(press : KeyPress) -> Bool {
  press.key == "Escape" && !press.composing
}

///|
fn grid_width_of(measured : Double) -> Int32 {
  measured.to_int().max(MIN_GRID_WIDTH)
}

///|
fn[K] notice_of(seed : Seed[K]) -> Notice {
  match (seed.deletion, seed.opening, seed.status) {
    (Pending, _, _) => Progress("Deleting")
    (Failed(_), _, _) => Problem("Delete failed")
    (Available(_) | Blocked, Loading, _) => Progress("Loading document")
    (Available(_) | Blocked, Retryable, _) => Problem("Retry opening")
    (Available(_) | Blocked, Idle, Unsaved) => NotSaved
    (Available(_) | Blocked, Idle, Saved) => Quiet
  }
}

///|
fn actions_of(deletion : @recent_documents.DeletionAvailability) -> Actions {
  match deletion {
    Available(_) | Failed(_) => ChooseOrDelete
    Blocked => ChooseOnly
    Pending => Neither
  }
}

///|
fn is_japanese(text : String) -> Bool {
  text.iter().any(c => c.to_int() >= 0x3040 && c.to_int() < 0x3100)
}

///|
fn[K] Card::of(seed : Seed[K], previous : Card[K]?) -> Card[K] {
  let (lead, search_text, japanese) = match previous {
    Some(card) if card.text == seed.text =>
      (card.lead, card.search_text, card.japanese)
    _ =>
      (
        @document_lead.extract(seed.text),
        @text_search.Searchable::of(seed.text),
        is_japanese(seed.text),
      )
  }
  {
    key: seed.key,
    href: seed.href,
    text: seed.text,
    changed_at: seed.changed_at,
    lead,
    japanese,
    search_text,
    notice: notice_of(seed),
    actions: actions_of(seed.deletion),
  }
}

///|
fn[K : Eq + Hash] cards_of(
  seeds : ArrayView[Seed[K]],
  previous : Array[Card[K]],
) -> Array[Card[K]] {
  let displaced : Map[K, Card[K]] = Map([])
  for i, card in previous {
    if i >= seeds.length() || seeds[i].key != card.key {
      displaced[card.key] = card
    }
  }
  seeds.mapi((i, seed) => {
    let old = match previous.get(i) {
      Some(card) if card.key == seed.key => Some(card)
      _ => displaced.get(seed.key)
    }
    Card::of(seed, old)
  })
}

///|
fn[K] card_label(card : Card[K]) -> String {
  match card.lead.primary() {
    "" => "Empty document"
    primary => primary
  }
}

///|
fn is_wide(lead : @document_lead.DocumentLead) -> Bool {
  if lead.form() is Code {
    lead.primary().split("\n").any(line => line.length() > 44)
  } else {
    lead.description().length() > 200
  }
}

///|
fn columns_for(grid_width~ : Int32, min_column~ : Int32) -> Columns {
  let count = ((grid_width + GAP) / (min_column + GAP)).max(1)
  { count, width: (grid_width - GAP * (count - 1)) / count, }
}

///|
fn Columns::span_width(self : Columns, span : Int32) -> Int32 {
  span * self.width + (span - 1) * GAP
}

///|
fn[K] may_be_wide(card : Card[K], columns : Columns) -> Bool {
  columns.count >= 3 && is_wide(card.lead)
}

///|
fn[K] Card::measure(self : Card[K], width : Int32) -> CardMeasure {
  { width, lead: self.lead, japanese: self.japanese, }
}

///|
fn[K] pack_cards(
  cards : Array[Card[K]],
  columns : Columns,
  heights : @hashmap.HashMap[CardMeasure, Int32],
) -> Packed[K] {
  let step = columns.width + GAP
  let starts = Array::makei(columns.count, i => i * step)
  let packer = try! @skyline.Packer(width=columns.count * step)
  let placed = []
  for card in cards {
    guard heights.get(card.measure(columns.width)) is Some(narrow) else {
      continue
    }
    let (span, height) = if may_be_wide(card, columns) {
      guard heights.get(card.measure(columns.span_width(2))) is Some(wide) else {
        continue
      }
      let size = try! @skyline.Size(width=2 * step, height=wide + GAP)
      if (try! packer.preview(size, allowed_x=starts)) is Some(preview) &&
        preview.trapped_area <= FALLBACK_GAP.to_int64() * step.to_int64() {
        (2, wide)
      } else {
        (1, narrow)
      }
    } else {
      (1, narrow)
    }
    let size = try! @skyline.Size(width=span * step, height=height + GAP)
    let p = try! packer.place_constrained(size, starts)
    placed.push(Placed::{
      card,
      rect: { left: p.x, top: p.y, width: columns.span_width(span), height, },
    })
  }
  { cards: placed, height: (packer.height() - GAP).max(0), }
}

///|
fn[K : Eq] focus_at(cards : Array[Placed[K]], focused : K?) -> Int32 {
  guard focused is Some(key) else { return 0 }
  cards.search_by(c => c.card.key == key).unwrap_or(0)
}

///|
fn[K : Eq] neighbour(
  cards : Array[Placed[K]],
  focused : K?,
  direction : Direction,
) -> Placed[K]? {
  if direction is First {
    return cards.get(0)
  }
  if direction is Last {
    return cards.last()
  }
  let at = focus_at(cards, focused)
  guard cards.get(at) is Some({ rect: from, .. }) else { return None }
  let middle = (from.top + from.bottom()) / 2
  let mut best : (Placed[K], Double)? = None
  for i, placed in cards {
    if i == at {
      continue
    }
    let card = placed.rect
    let shares_col = card.right().min(from.right()) - card.left.max(from.left) >
      1
    let shares_row = card.bottom().min(from.bottom()) - card.top.max(from.top) >
      1
    let col_drift = (card.left - from.left).abs().to_double() / 1000.0
    let row_drift = ((card.top + card.bottom()) / 2 - middle).abs().to_double() /
      1000.0
    let dist : Double? = match direction {
      Down if card.top >= from.bottom() && shares_col =>
        Some((card.top - from.bottom()).to_double() + col_drift)
      Up if card.bottom() <= from.top && shares_col =>
        Some((from.top - card.bottom()).to_double() + col_drift)
      Right if card.left >= from.right() && shares_row =>
        Some((card.left - from.right()).to_double() + row_drift)
      Left if card.right() <= from.left && shares_row =>
        Some((from.left - card.right()).to_double() + row_drift)
      _ => None
    }
    match (dist, best) {
      (Some(d), None) => best = Some((placed, d))
      (Some(d), Some((_, b))) if d < b => best = Some((placed, d))
      _ => ()
    }
  }
  match (best, direction) {
    (Some((card, _)), _) => Some(card)
    (None, Right) => cards.get(at + 1)
    (None, Left) => cards.get(at - 1)
    _ => None
  }
}

///|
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
fn[K] DocumentIndex::held(self : DocumentIndex[K]) -> Bool {
  self.presence is Covered || !self.pending.is_empty()
}

///|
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
fn[K] columns(index : DocumentIndex[K]) -> Columns? {
  index.grid_width.map(w => columns_for(grid_width=w, min_column=MIN_COLUMN))
}

///|
fn[K] plan(index : DocumentIndex[K]) -> DocumentIndex[K] {
  guard columns(index) is Some(columns) else { return index }
  let wanted : Set[CardMeasure] = Set([])
  for card in index.cards {
    wanted.insert(card.measure(columns.span_width(1)))
    if may_be_wide(card, columns) {
      wanted.insert(card.measure(columns.span_width(2)))
    }
  }
  let heights = index.heights.filter((key, _) => wanted.remove_and_check(key))
  settled({ ..index, heights, pending: wanted.to_array(), })
}

///|
fn[K] to_measure(index : DocumentIndex[K]) -> Array[CardMeasure] {
  match (index.presence, index.resize) {
    (InFront, Steady) => index.pending
    _ => []
  }
}

///|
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
  guard index.presence is InFront else { return updated }
  if updated.matches.length() == cards.length() &&
    reuse_layout(index, cards) is Some(grid) {
    return { ..updated, grid: Some(grid), }
  }
  plan_listing(updated)
}

///|
fn[K : Eq + Hash] plan_listing(index : DocumentIndex[K]) -> DocumentIndex[K] {
  let next = plan(index)
  if next.cards.is_empty() {
    return { ..next, grid: None, }
  }
  guard !next.pending.is_empty() && index.grid is Some(frame) else {
    return next
  }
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
  {
    ..next,
    grid: Some({ ..frame, visible: { ..frame.visible, cards: kept, }, }),
  }
}

///|
fn[K : Show] card_dom_id(key : K) -> String {
  "card-\{key}"
}

///|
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
pub fn[K] DocumentIndex::covered(self : DocumentIndex[K]) -> DocumentIndex[K] {
  { ..self, presence: Covered, }
}

///|
pub fn[K : Eq + Hash] DocumentIndex::shown(
  self : DocumentIndex[K],
) -> DocumentIndex[K] {
  match self.presence {
    InFront => self
    Covered => plan_listing({ ..self, presence: InFront, resize: Steady, })
  }
}

///|
fn[K : Eq] DocumentIndex::return_focus(
  self : DocumentIndex[K],
) -> DocumentIndex[K] {
  { ..self, focused: selected(self).map(c => c.key), focus_pending: true, }
}

///|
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
        width if index.heights.length() == 0 =>
          (plan({ ..index, grid_width: Some(width), }), @cmd.none)
        width => {
          let next = { ..index, grid_width: Some(width), resize: Resizing, }
          guard index.presence is InFront && index.grid is Some(layout) else {
            return (next, @cmd.none)
          }
          let shown = layout.columns
          let target = columns_for(grid_width=width, min_column=MIN_COLUMN)
          guard target.width == shown.width && target.count != shown.count else {
            return (next, @cmd.none)
          }
          (plan(next), @cmd.none)
        }
      }
    ResizeSettled => (plan({ ..index, resize: Steady, }), @cmd.none)
    CardsMeasured(measured) => {
      guard !measured.is_empty() &&
        measured.map(pair => pair.0) == to_measure(index) else {
        return (index, @cmd.none)
      }
      let heights = measured.fold(init=index.heights, (h, pair) => {
        h.insert(pair.0, pair.1)
      })
      (settled({ ..index, heights, pending: [], }), @cmd.none)
    }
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
fn[K : Eq] tab_stop(index : DocumentIndex[K]) -> K? {
  guard index.grid is Some(layout) else { return None }
  let cards = layout.visible.cards
  cards.get(focus_at(cards, index.focused)).map(p => p.card.key)
}

///|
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
